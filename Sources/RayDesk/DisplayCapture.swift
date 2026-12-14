import ScreenCaptureKit
import CoreMedia
import CoreVideo
import QuartzCore

struct CaptureRecovery {
    enum Failure {
        case streamError
        case firstFrameTimeout
    }

    private enum Phase {
        case stopped
        case awaitingFrame(UUID)
        case live(UUID)
        case awaitingRetry(UUID)
    }

    private var phase = Phase.stopped
    private var nextDelay: TimeInterval = 1

    var activeAttempt: UUID? {
        switch phase {
        case .awaitingFrame(let attempt), .live(let attempt): return attempt
        case .stopped, .awaitingRetry: return nil
        }
    }

    var isLive: Bool {
        if case .live = phase { return true }
        return false
    }

    mutating func start() -> UUID {
        nextDelay = 1
        return beginAttempt()
    }

    mutating func stop() {
        phase = .stopped
    }

    func acceptsEvents(from attempt: UUID) -> Bool {
        activeAttempt == attempt
    }

    mutating func receiveFrame(from attempt: UUID) -> Bool {
        guard acceptsEvents(from: attempt) else { return false }
        if !isLive {
            phase = .live(attempt)
            nextDelay = 1
        }
        return true
    }

    mutating func fail(_ attempt: UUID, because failure: Failure) -> TimeInterval? {
        guard acceptsEvents(from: attempt), failure != .firstFrameTimeout || !isLive else { return nil }
        phase = .awaitingRetry(attempt)
        let delay = nextDelay
        nextDelay = min(delay * 2, 8)
        return delay
    }

    mutating func retry(after failedAttempt: UUID) -> UUID? {
        guard case .awaitingRetry(let attempt) = phase, attempt == failedAttempt else { return nil }
        return beginAttempt()
    }

    private mutating func beginAttempt() -> UUID {
        let attempt = UUID()
        phase = .awaitingFrame(attempt)
        return attempt
    }
}

final class DisplayCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private struct Request {
        let id = UUID()
        let displayID: CGDirectDisplayID
        let width: Int
        let height: Int
        let verifyFirstFrame: Bool
    }

    private static let firstFrameTimeout: Duration = .seconds(8)

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "raydesk.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var recovery = CaptureRecovery()
    private var request: Request?
    private var started: CheckedContinuation<Void, Never>?
    private var startup: Task<Void, Never>?
    private var firstFrameDeadline: Task<Void, Never>?
    private var pendingRetry: Task<Void, Never>?
    private var latest: CVPixelBuffer?
    private var generation = 0
    private var lastArrival: TimeInterval?

    init(initialFrame: CVPixelBuffer? = nil) {
        latest = initialFrame
        generation = initialFrame == nil ? 0 : 1
        super.init()
    }

    var hasLiveCapture: Bool {
        lock.withLock { recovery.isLive }
    }

    /// Число секунд с последнего полного кадра текущего потока или `nil` до его получения.
    var silentFor: TimeInterval? {
        lock.withLock { lastArrival.map { CACurrentMediaTime() - $0 } }
    }

    /// Запускает захват с заданным размером в пикселях. При проверке режима ждёт полный
    /// кадр заданного размера и сообщает о первой ошибке запуска, иначе повторяет запуск.
    func start(displayID: CGDirectDisplayID, width: Int, height: Int, verifyFirstFrame: Bool = false) async throws {
        let request = Request(displayID: displayID, width: width, height: height, verifyFirstFrame: verifyFirstFrame)
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let previous = lock.withLock { () -> SCStream? in
                    guard !Task.isCancelled else {
                        continuation.resume()
                        return nil
                    }
                    let previous = stopLocked()
                    self.request = request
                    started = continuation
                    let attempt = recovery.start()
                    launchAttempt(attempt, request: request)
                    return previous
                }
                previous?.stopCapture(completionHandler: nil)
            }
        } onCancel: {
            self.stop(requestID: request.id)
        }
        try Task.checkCancellation()
        if verifyFirstFrame {
            let confirmed = lock.withLock {
                guard self.request?.id == request.id, recovery.isLive, let latest else { return false }
                return CVPixelBufferGetWidth(latest) == width && CVPixelBufferGetHeight(latest) == height
            }
            guard confirmed else {
                stop(requestID: request.id)
                throw CaptureError.unconfirmedFrame
            }
        }
    }

    func stop() {
        stop(requestID: nil)
    }

    deinit {
        stop()
    }

    private func stop(requestID: UUID?) {
        let previous = lock.withLock { () -> SCStream? in
            guard requestID == nil || request?.id == requestID else { return nil }
            return stopLocked()
        }
        previous?.stopCapture(completionHandler: nil)
    }

    private func stopLocked() -> SCStream? {
        recovery.stop()
        request = nil
        pendingRetry?.cancel()
        pendingRetry = nil
        finishStart()
        return retireAttempt()
    }

    private func retireAttempt() -> SCStream? {
        startup?.cancel()
        startup = nil
        firstFrameDeadline?.cancel()
        firstFrameDeadline = nil
        latest = nil
        lastArrival = nil
        let previous = stream
        stream = nil
        return previous
    }

    private func finishStart() {
        started?.resume()
        started = nil
    }

    private func launchAttempt(_ attempt: UUID, request: Request) {
        firstFrameDeadline = Task.detached { [weak self] in
            do {
                try await Task.sleep(for: Self.firstFrameTimeout)
                self?.handleFailure(attempt, because: .firstFrameTimeout, error: CaptureError.firstFrameTimeout)
            } catch {}
        }
        startup = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let display = try await Self.findDisplay(request.displayID)
                try Task.checkCancellation()
                guard let stream = try self?.makeStream(display: display, request: request),
                      self?.install(stream, for: attempt) == true else { return }
                try Task.checkCancellation()
                try await stream.startCapture()
                if self?.completeStartup(for: attempt) != true {
                    try? await stream.stopCapture()
                }
            } catch {
                self?.handleFailure(attempt, because: .streamError, error: error)
            }
        }
    }

    private static func findDisplay(_ displayID: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<40 {
            try Task.checkCancellation()
            guard CGPreflightScreenCaptureAccess() else { throw CaptureError.accessDenied }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let display = content.displays.first(where: { $0.displayID == displayID }) { return display }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CaptureError.displayNotFound
    }

    private func makeStream(display: SCDisplay, request: Request) throws -> SCStream {
        let config = SCStreamConfiguration()
        config.width = request.width
        config.height = request.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.showsCursor = true
        config.queueDepth = 5

        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        return stream
    }

    private func install(_ stream: SCStream, for attempt: UUID) -> Bool {
        lock.withLock {
            guard recovery.acceptsEvents(from: attempt) else { return false }
            self.stream = stream
            return true
        }
    }

    private func completeStartup(for attempt: UUID) -> Bool {
        lock.withLock {
            guard recovery.acceptsEvents(from: attempt) else { return false }
            startup = nil
            if request?.verifyFirstFrame != true { finishStart() }
            return true
        }
    }

    private func handleFailure(_ attempt: UUID, because failure: CaptureRecovery.Failure, error: Error) {
        let result = lock.withLock { () -> (SCStream?, CGDirectDisplayID)? in
            guard let request, let delay = recovery.fail(attempt, because: failure) else { return nil }
            if request.verifyFirstFrame && started != nil {
                return (stopLocked(), request.displayID)
            }
            let previous = retireAttempt()
            pendingRetry = Task.detached { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                    self?.retry(after: attempt, request: request)
                } catch {}
            }
            return (previous, request.displayID)
        }
        guard let (previous, displayID) = result else { return }
        previous?.stopCapture(completionHandler: nil)
        NSLog("RayDesk: capture failed for display \(displayID): \(error)")
    }

    private func retry(after failedAttempt: UUID, request: Request) {
        lock.withLock {
            guard let attempt = recovery.retry(after: failedAttempt) else { return }
            pendingRetry = nil
            launchAttempt(attempt, request: request)
        }
    }

    func takeFrame(newerThan seen: inout Int) -> CVPixelBuffer? {
        lock.withLock {
            guard generation != seen else { return nil }
            seen = generation
            return latest
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        lock.withLock {
            guard self.stream === stream, let attempt = recovery.activeAttempt,
                  recovery.receiveFrame(from: attempt) else { return }
            firstFrameDeadline?.cancel()
            firstFrameDeadline = nil
            latest = pixelBuffer
            generation &+= 1
            lastArrival = CACurrentMediaTime()
            finishStart()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard let attempt = lock.withLock({ self.stream === stream ? recovery.activeAttempt : nil }) else { return }
        handleFailure(attempt, because: .streamError, error: error)
    }

    enum CaptureError: Error { case displayNotFound, firstFrameTimeout, accessDenied, unconfirmedFrame }
}
