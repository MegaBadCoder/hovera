import MetalKit
import RayDeskCore
import simd

struct ReprojectionPose {
    let orientation: simd_quatd
    let horizon: Double
}

struct ReprojectionPoseSource {
    let external: Bool
    let sample: (Double) -> ReprojectionPose?

    static func viture(_ tracker: VitureTracker, clock: @escaping () -> Double = CACurrentMediaTime) -> Self {
        Self(external: true) { [weak tracker] time in
            guard let tracker else { return nil }
            let ahead = max(0, min(0.05, time - clock()))
            guard let pose = tracker.poseSample(predictTime: ahead) else { return nil }
            return ReprojectionPose(orientation: pose.pose.orientation, horizon: pose.predictionHorizon)
        }
    }

    static func rayNeo(_ filter: OrientationFilter, bias: Double, limit: Double, fallback: Double) -> Self {
        Self(external: false) { time in
            let pose = filter.prediction(at: time, bias: bias, limit: limit, fallback: fallback)
            return ReprojectionPose(orientation: pose.orientation, horizon: pose.horizon)
        }
    }
}

struct ReprojectionFrame {
    let orientation: simd_quatd
    let position: SIMD3<Double>
    let verticalFOV: Float
    let calibration: ViewCalibration
    let source: ReprojectionPoseSource
    let worldLocked: Bool
    let smoothing: Bool
    let epoch: Int
    let created: Double
}

typealias ReprojectionFramePool = CompletedFramePool<RotationalCompositor.Target, ReprojectionFrame>

final class AsyncReprojection: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    struct State {
        var presented = 0
        var submitted = 0
        var reused = 0
        var failed = 0
        var dropped = 0
        var frameAge = 0.0
        var maximumFrameAge = 0.0
        var maximumPresentGap = 0.0
        var lastPresentedTime = 0.0
        var orientation: simd_quatd?
        var position = SIMD3<Double>.zero
        var horizon = 0.0
        var angle = 0.0
        var external = false
        var epoch = -1
        var error: String?
    }

    private let queue: MTLCommandQueue
    private let compositor: RotationalCompositor
    private let lock = NSLock()
    private let submissionLock = NSLock()
    private var pool: ReprojectionFramePool?
    private var state = State()
    private var runLoop: CFRunLoop?
    private var stopping = false
    private var thread: Thread?
    private let stopped = DispatchSemaphore(value: 0)
    private var stabilizer = OrientationStabilizer.worldLocked
    private var lastSampleTime: Double?
    private var lastOrientation: simd_quatd?
    private var epoch = -1
    private var lastSequence = -1
    private var inFlight = 0

    init(device: MTLDevice, pixelFormat: MTLPixelFormat) throws {
        guard let queue = device.makeCommandQueue() else { throw Renderer.RendererError.noMetal }
        self.queue = queue
        queue.label = "Independent rotational reprojection"
        compositor = try RotationalCompositor(device: device, pixelFormat: pixelFormat,
                                              depthFormat: .depth32Float, sampleCount: 4)
        super.init()
    }

    var snapshot: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func use(_ pool: ReprojectionFramePool?) {
        submissionLock.lock()
        defer { submissionLock.unlock() }
        lock.lock()
        self.pool = pool
        state.orientation = nil
        lock.unlock()
    }

    @discardableResult
    func submit(using expectedPool: ReprojectionFramePool, _ body: () -> Void) -> Bool {
        submissionLock.lock()
        defer { submissionLock.unlock() }
        lock.lock()
        let acceptsFrame = !stopping && pool === expectedPool
        lock.unlock()
        guard acceptsFrame else { return false }
        body()
        return true
    }

    func start(layer: CAMetalLayer, framesPerSecond: Int) {
        precondition(thread == nil)
        let thread = Thread { [self] in
            autoreleasepool {
                let link = CAMetalDisplayLink(metalLayer: layer)
                link.preferredFrameLatency = 2
                let rate = Float(max(1, framesPerSecond))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                link.delegate = self
                lock.lock()
                runLoop = CFRunLoopGetCurrent()
                let shouldStop = stopping
                lock.unlock()
                if !shouldStop {
                    link.add(to: .current, forMode: .default)
                    CFRunLoopRun()
                }
                link.invalidate()
                lock.lock()
                runLoop = nil
                lock.unlock()
                stopped.signal()
            }
        }
        thread.name = "RayDesk independent reprojection"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    func stop() {
        guard thread != nil else { return }
        submissionLock.lock()
        lock.lock()
        stopping = true
        let loop = runLoop
        pool = nil
        lock.unlock()
        submissionLock.unlock()
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
        }
        if stopped.wait(timeout: .now() + 2) == .timedOut {
            log("independent reprojection: worker stop timed out")
        }
        thread = nil
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        autoreleasepool {
            lock.lock()
            let currentPool = pool
            let canSubmit = !stopping && inFlight < 2
            lock.unlock()
            guard canSubmit, let currentPool, let read = currentPool.acquire() else { return }
            let target = read.resource
            let texture = update.drawable.texture
            guard target.displaySize == SIMD2(texture.width, texture.height) else {
                currentPool.release(read)
                return
            }
            let frame = read.metadata
            let now = CACurrentMediaTime()
            if epoch != frame.epoch {
                epoch = frame.epoch
                stabilizer = .worldLocked
                lastSampleTime = nil
                lastOrientation = nil
                lastSequence = -1
            }
            let pose = frame.worldLocked ? frame.source.sample(max(now, update.targetPresentationTimestamp)) : nil
            var head = frame.orientation
            if frame.worldLocked {
                if let pose { lastOrientation = frame.calibration.apply(to: pose.orientation) }
                head = lastOrientation ?? frame.orientation
                if frame.smoothing {
                    let dt = lastSampleTime.map { now - $0 } ?? 0
                    if dt > 0.1 { stabilizer = .worldLocked }
                    head = stabilizer.filter(head, dt: dt)
                }
            }
            lastSampleTime = now
            let warp = RotationalReprojection(scene: frame.orientation, display: head,
                                             verticalFOV: frame.verticalFOV,
                                             aspect: Float(target.displaySize.x) / Float(target.displaySize.y),
                                             overscan: target.overscan)
            guard let command = queue.makeCommandBuffer() else {
                currentPool.release(read)
                recordFailure("command buffer allocation")
                return
            }
            do {
                try compositor.encode(warp, source: target.color, destination: texture, commandBuffer: command)
            } catch {
                currentPool.release(read)
                recordFailure(String(describing: error))
                return
            }
            let age = now - frame.created
            let angle = 2 * acos(min(1, abs(simd_dot(frame.orientation.vector, head.vector))))
            let displayHead = head
            let accepted = submit(using: currentPool) {
                lock.lock()
                inFlight += 1
                state.submitted += 1
                if lastSequence == read.ticket.sequence { state.reused += 1 }
                state.frameAge = age
                state.maximumFrameAge = max(state.maximumFrameAge, age)
                lock.unlock()
                lastSequence = read.ticket.sequence
                command.addCompletedHandler { [self] command in
                    currentPool.release(read)
                    lock.lock()
                    inFlight -= 1
                    if command.status == .error {
                        state.failed += 1
                        state.error = command.error?.localizedDescription ?? "GPU command failed"
                    }
                    lock.unlock()
                }
                update.drawable.addPresentedHandler { [self] drawable in
                    lock.lock()
                    defer { lock.unlock() }
                    let time = drawable.presentedTime
                    guard time > 0 else { state.dropped += 1; return }
                    guard pool === currentPool else { return }
                    state.presented += 1
                    if state.lastPresentedTime > 0 {
                        state.maximumPresentGap = max(state.maximumPresentGap, time - state.lastPresentedTime)
                    }
                    state.lastPresentedTime = time
                    state.orientation = displayHead
                    state.position = frame.position
                    state.horizon = pose?.horizon ?? 0
                    state.angle = angle
                    state.external = frame.source.external
                    state.epoch = frame.epoch
                }
                command.present(update.drawable)
                command.commit()
            }
            if !accepted { currentPool.release(read) }
        }
    }

    private func recordFailure(_ message: String) {
        lock.lock()
        state.failed += 1
        state.error = message
        lock.unlock()
    }
}
