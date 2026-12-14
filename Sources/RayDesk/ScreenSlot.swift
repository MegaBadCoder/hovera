import CoreGraphics
import RayDeskCore
import MetalKit

final class ScreenSlot {
    let index: Int
    let virtualScreen: VirtualScreen
    let contents = CapturedTexture()
    var capture: DisplayCapture { contents.capture }
    var texture: MTLTexture? { contents.texture }
    private var cached: CGDirectDisplayID?
    private var configuration: Task<Void, Never>?
    var isConfiguring: Bool { configuration != nil }
    private(set) var resolution = VirtualResolution.standard
    private(set) var switchingResolution = false
    var showsLiveFrame: Bool { hasLiveCapture }

    /// Есть ли полный кадр от текущего потока захвата.
    var hasLiveCapture: Bool { capture.hasLiveCapture }

    /// Минимальная пауза между кадрами для диагностики, в секундах.
    static let stallThreshold: TimeInterval = 0.8

    /// Сколько панель молчит прямо сейчас, если молчит дольше порога.
    var stall: TimeInterval? {
        guard let silentFor = capture.silentFor, silentFor > Self.stallThreshold else { return nil }
        return silentFor
    }

    var displayBounds: CGRect { CGDisplayBounds(displayID) }

    /// Номер дисплея, который оконный сервер выдал этому виртуальному экрану.
    ///
    /// Номера меняются от запуска к запуску, порядок в списке дисплеев тоже: без опознания
    /// по серийному номеру экран получал чужие координаты и переезжал при каждом старте.
    var displayID: CGDirectDisplayID {
        if let cached { return cached }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        for id in ids where CGDisplayVendorNumber(id) == VirtualScreen.vendorID && CGDisplaySerialNumber(id) == virtualScreen.serialNumber {
            cached = id
            return id
        }
        return virtualScreen.displayID
    }

    func invalidateDisplayID() {
        cached = nil
    }

    init(index: Int, family: GlassesDisplayFamily? = nil) {
        self.index = index
        virtualScreen = VirtualScreen(index: index, family: family)
    }

    func start(selecting selection: VirtualResolution? = nil,
               arrange: @escaping @MainActor () throws -> Void,
               failed: @escaping @MainActor (VirtualResolution) -> Void) {
        invalidateDisplayID()
        let change = ResolutionChange(index: index, previous: resolution, selection: selection)
        configuration?.cancel()
        switchingResolution = selection != nil
        configuration = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    switchingResolution = false
                    configuration = nil
                }
            }
            do {
                try await change.apply { mode, verify in
                    if !verify { self.switchingResolution = false }
                    try await self.activate(mode, verify: verify, arrange: arrange)
                } failed: { mode, error in
                    log("virtual display \(self.index + 1): \(mode.dimensions) failed: \(error)")
                    failed(mode)
                }
            } catch {
                guard !Task.isCancelled else { return }
                capture.stop()
                log("virtual display \(index + 1): restore failed: \(error)")
            }
        }
    }

    @MainActor
    private func activate(_ target: VirtualResolution, verify: Bool, arrange: () throws -> Void) async throws {
        let id = displayID
        try await virtualScreen.activate(target, on: id)
        try arrange()
        try await capture.start(displayID: id, width: target.pixelWidth, height: target.pixelHeight,
                                verifyFirstFrame: verify)
        try Task.checkCancellation()
        guard !verify || virtualScreen.isActive(target, on: id) else { throw VirtualScreen.ModeError.unconfirmed }
        resolution = target
        log("virtual display \(index + 1): \(target.dimensions) · \(target.pixelWidth)×\(target.pixelHeight) px @\(Int(virtualScreen.refreshRate ?? 0)) Hz · live=\(hasLiveCapture)")
    }

    func stop() {
        configuration?.cancel()
        configuration = nil
        switchingResolution = false
        capture.stop()
    }

    /// Возвращает готовность текущего потока захвата к показу.
    func noteFrameArrived() -> Bool {
        showsLiveFrame
    }
}
