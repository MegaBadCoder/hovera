import Foundation
import IOKit.hid
import simd
import RayDeskCore

/// Политика восстановления HID-потока IMU очков RayNeo.
///
/// Состояние меняют только события устройства, время приходит параметром,
/// поэтому повторы команды запуска детерминированы и проверяются тестами.
struct RayNeoRecovery {
    /// Пороги политики в секундах.
    struct Thresholds: Equatable {
        /// Сколько ждать первый отсчёт после подключения.
        var firstSample: TimeInterval = 1.2
        /// Тишина после живого потока, после которой он считается пропавшим.
        var stalledStream: TimeInterval = 1.5
        /// Возраст последнего отсчёта, при котором он ещё считается свежим.
        var freshSample: TimeInterval = 1.5
        /// Пауза перед первой повторной командой запуска.
        var retryDelay: TimeInterval = 0.5
        /// Верхняя граница паузы между повторными командами.
        var maximumRetryDelay: TimeInterval = 20

        static let standard = Thresholds()
    }

    /// Действие, которое поток HID выполняет сразу после опроса.
    enum Action: Equatable {
        /// Отправить устройству команду запуска IMU.
        case sendStartCommand
        /// Повторно открыть HID-менеджер.
        case reopenManager
    }

    private let thresholds: Thresholds
    private var lastEventTime = -TimeInterval.infinity
    private var attachedAt: TimeInterval?
    private var lastSampleAt: TimeInterval?
    private var nextAttemptAt: TimeInterval = 0
    private var retryDelay: TimeInterval
    private var needsManagerReopen = false

    init(thresholds: Thresholds = .standard) {
        self.thresholds = thresholds
        retryDelay = thresholds.retryDelay
    }

    /// Признак подключённого устройства по последнему событию HID.
    var isAttached: Bool {
        attachedAt != nil
    }

    /// Свежий ли последний отсчёт к моменту `now`.
    func isFresh(at now: TimeInterval) -> Bool {
        guard let lastSampleAt else { return false }
        return now - lastSampleAt <= thresholds.freshSample
    }

    /// Устройство подключилось: готова немедленная команда запуска IMU.
    @discardableResult
    mutating func attached(at now: TimeInterval) -> Action? {
        guard accept(now) else { return nil }
        attachedAt = now
        lastSampleAt = nil
        needsManagerReopen = false
        resetRetry(after: now)
        return .sendStartCommand
    }

    /// Устройство отключилось: повторы прекращаются до следующего подключения.
    mutating func detached(at now: TimeInterval) {
        guard accept(now) else { return }
        attachedAt = nil
        lastSampleAt = nil
        resetRetry(after: now)
    }

    /// Пришёл декодированный отсчёт: он сбрасывает рост паузы.
    mutating func sample(at now: TimeInterval) {
        guard accept(now), isAttached else { return }
        lastSampleAt = now
        resetRetry(after: now)
    }

    /// Команда запуска не записалась в устройство: повтор не раньше базовой паузы,
    /// наращивание паузы уже сделал `poll`.
    mutating func commandFailed(at now: TimeInterval) {
        guard accept(now) else { return }
        nextAttemptAt = max(nextAttemptAt, now + thresholds.retryDelay)
    }

    /// HID-менеджер открылся.
    mutating func managerOpened(at now: TimeInterval) {
        guard accept(now) else { return }
        needsManagerReopen = false
        resetRetry(after: now)
    }

    /// HID-менеджер не открылся: нужен повтор с нарастающей паузой.
    mutating func managerOpenFailed(at now: TimeInterval) {
        guard accept(now) else { return }
        needsManagerReopen = true
        scheduleRetry(at: now)
    }

    /// Решение для очередного тика сторожа, `nil` — действовать не нужно.
    mutating func poll(at now: TimeInterval) -> Action? {
        guard accept(now) else { return nil }
        if let attachedAt {
            let reference = lastSampleAt ?? attachedAt
            let window = lastSampleAt == nil ? thresholds.firstSample : thresholds.stalledStream
            guard now - reference >= window, now >= nextAttemptAt else { return nil }
            scheduleRetry(at: now)
            return .sendStartCommand
        }
        guard needsManagerReopen, now >= nextAttemptAt else { return nil }
        needsManagerReopen = false
        return .reopenManager
    }

    private mutating func resetRetry(after now: TimeInterval) {
        nextAttemptAt = now
        retryDelay = thresholds.retryDelay
    }

    private mutating func scheduleRetry(at now: TimeInterval) {
        nextAttemptAt = now + retryDelay
        retryDelay = min(retryDelay * 2, thresholds.maximumRetryDelay)
    }

    private mutating func accept(_ now: TimeInterval) -> Bool {
        guard now.isFinite, now >= lastEventTime else { return false }
        lastEventTime = now
        return true
    }
}

final class GlassesIMU {
    private let filter: OrientationFilter
    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var watchdog: Timer?
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var decoder = RayNeoProtocol.Decoder()
    private var recovery = RayNeoRecovery()
    private var samplesSinceLastRead = 0
    private var lastReadTime = Date()
    private var lastSampleTime: TimeInterval?
    private var connected = false
    private var measuredTemperature = 0.0
    private var stopped = false
    private var compassFitter: HardIronFitter?
    var recorder: IMURecorder?
    private var sink: ((IMUSample) -> Void)?
    var sampleSink: ((IMUSample) -> Void)? {
        get { lock.withLock { sink } }
        set { lock.withLock { sink = newValue } }
    }

    init(filter: OrientationFilter) {
        self.filter = filter
    }

    deinit {
        stop()
        reportBuffer.deallocate()
    }

    /// Признак подключённых очков по последнему событию HID.
    var isConnected: Bool {
        lock.withLock { connected }
    }

    /// Температура датчика из последнего отсчёта, °C.
    var temperature: Double {
        lock.withLock { measuredTemperature }
    }

    /// Признак живого потока IMU: последний декодированный отсчёт не старше
    /// `RayNeoRecovery.Thresholds.standard.freshSample`. Отключение устройства и
    /// остановка обнуляют отметку, поэтому после них признак ложный.
    var hasFreshSamples: Bool {
        lock.withLock {
            guard !stopped, let lastSampleTime else { return false }
            return ProcessInfo.processInfo.systemUptime - lastSampleTime <= RayNeoRecovery.Thresholds.standard.freshSample
        }
    }

    func start() {
        let thread: Thread? = lock.withLock {
            guard self.thread == nil else { return nil }
            stopped = false
            let thread = Thread { [weak self] in self?.runHID() }
            thread.name = "raydesk.imu"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            return thread
        }
        thread?.start()
    }

    func stop() {
        let runLoop: CFRunLoop? = lock.withLock {
            stopped = true
            connected = false
            lastSampleTime = nil
            return self.runLoop
        }
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    func startCompassCalibration() {
        lock.withLock { compassFitter = HardIronFitter() }
    }

    func finishCompassCalibration() -> HardIronFitter? {
        lock.withLock {
            let fitter = compassFitter
            compassFitter = nil
            return fitter
        }
    }

    func takeSampleRate() -> Int {
        lock.withLock {
            let elapsed = Date().timeIntervalSince(lastReadTime)
            let rate = elapsed > 0 ? Double(samplesSinceLastRead) / elapsed : 0
            samplesSinceLastRead = 0
            lastReadTime = Date()
            return Int(rate.rounded())
        }
    }

    private var isStopped: Bool {
        lock.withLock { stopped }
    }

    private var uptime: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private func runHID() {
        let runLoop = CFRunLoopGetCurrent()
        lock.withLock { self.runLoop = runLoop }
        guard !isStopped else {
            lock.withLock {
                self.runLoop = nil
                thread = nil
            }
            return
        }
        addWatchdog()
        openManager()
        CFRunLoopRun()
        teardown()
    }

    private func addWatchdog() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.watchdogFired()
        }
        RunLoop.current.add(timer, forMode: .default)
        watchdog = timer
    }

    private func openManager() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: RayNeoProtocol.vendorID,
            kIOHIDProductIDKey: RayNeoProtocol.productID,
            kIOHIDPrimaryUsagePageKey: 0xFF00,
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<GlassesIMU>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<GlassesIMU>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        self.manager = manager
        connectManager()
    }

    private func connectManager() {
        guard let manager else { return }
        let now = uptime
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            log("RayNeo: IOHIDManagerOpen не удался, IOReturn \(hex(result)), повтор по таймеру")
            recovery.managerOpenFailed(at: now)
            return
        }
        recovery.managerOpened(at: now)
    }

    private func watchdogFired() {
        guard !isStopped else { CFRunLoopStop(CFRunLoopGetCurrent()); return }
        let now = uptime
        guard let action = recovery.poll(at: now) else { return }
        switch action {
        case .reopenManager:
            connectManager()
        case .sendStartCommand:
            guard let device else {
                recovery.detached(at: now)
                markDisconnected()
                return
            }
            if !send(RayNeoProtocol.startIMUCommand, to: device) {
                recovery.commandFailed(at: now)
            }
        }
    }

    private func attach(_ device: IOHIDDevice) {
        if let current = self.device, !isSameDevice(current, device) {
            unregister(current)
        }
        self.device = device
        filter.reset()
        decoder = RayNeoProtocol.Decoder()
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { context, _, sender, _, _, report, length in
            guard let context else { return }
            let imu = Unmanaged<GlassesIMU>.fromOpaque(context).takeUnretainedValue()
            guard imu.owns(sender) else { return }
            imu.handle(report: UnsafeBufferPointer(start: report, count: length))
        }, context)
        markConnected()
        let now = uptime
        if recovery.attached(at: now) == .sendStartCommand,
           !send(RayNeoProtocol.startIMUCommand, to: device) {
            recovery.commandFailed(at: now)
        }
    }

    private func detach(_ device: IOHIDDevice) {
        guard let current = self.device, isSameDevice(current, device) else { return }
        unregister(current)
        self.device = nil
        decoder = RayNeoProtocol.Decoder()
        recovery.detached(at: uptime)
        markDisconnected()
    }

    private func unregister(_ device: IOHIDDevice) {
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, nil, nil)
    }

    private func isSameDevice(_ lhs: IOHIDDevice, _ rhs: IOHIDDevice) -> Bool {
        Unmanaged.passUnretained(lhs).toOpaque() == Unmanaged.passUnretained(rhs).toOpaque()
    }

    private func owns(_ sender: UnsafeMutableRawPointer?) -> Bool {
        guard let device else { return false }
        guard let sender else { return true }
        let object = Unmanaged<AnyObject>.fromOpaque(sender).takeUnretainedValue()
        return CFEqual(object as CFTypeRef, device as CFTypeRef)
    }

    private func markConnected() {
        lock.withLock {
            guard !stopped else { return }
            connected = true
            lastSampleTime = nil
            samplesSinceLastRead = 0
            lastReadTime = Date()
        }
    }

    private func markDisconnected() {
        lock.withLock {
            connected = false
            lastSampleTime = nil
        }
    }

    private func teardown() {
        if let device { _ = send(RayNeoProtocol.stopIMUCommand, to: device) }
        if let device { unregister(device) }
        watchdog?.invalidate()
        watchdog = nil
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = nil
        }
        device = nil
        recovery.detached(at: uptime)
        markDisconnected()
        lock.withLock {
            runLoop = nil
            thread = nil
        }
    }

    @discardableResult
    private func send(_ command: [UInt8], to device: IOHIDDevice) -> Bool {
        guard !command.isEmpty else { return false }
        var bytes = command + [UInt8](repeating: 0, count: max(0, 64 - command.count))
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, &bytes, bytes.count)
        guard result == kIOReturnSuccess else {
            log("RayNeo: команда \(String(format: "0x%02X", command[0])) не записалась, IOReturn \(hex(result))")
            return false
        }
        return true
    }

    private func hex(_ value: Int32) -> String {
        String(format: "0x%08X", UInt32(bitPattern: value))
    }

    func handle(report: UnsafeBufferPointer<UInt8>) {
        let now = uptime
        guard !isStopped, let sample = decoder.decode(report) else { return }
        recorder?.record(sample)
        sampleSink?(sample)
        guard !isStopped else { return }
        filter.update(gyro: sample.gyro, accel: sample.accel, magnetometer: sample.magnetometer,
                      temperature: sample.temperature, dt: sample.dt, sampleTime: now)
        recovery.sample(at: now)
        lock.withLock {
            guard !stopped else { return }
            measuredTemperature = sample.temperature
            lastSampleTime = now
            samplesSinceLastRead += 1
            if let magnetometer = sample.magnetometer, compassFitter != nil {
                compassFitter?.add(magnetometer: magnetometer, up: simd_normalize(sample.accel), orientation: filter.orientation(predictAhead: 0))
            }
        }
    }
}
