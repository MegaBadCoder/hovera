import Foundation
import RayDeskCore
import simd
import VitureSDK

/// Трекер VITURE: держит дескриптор SDK, отдаёт позу и переносит опору.
final class VitureTracker {
    /// Ошибки запуска трекера.
    enum StartError: Error {
        /// SDK не загрузился: библиотеки нет или в ней нет нужных функций.
        case sdkUnavailable(String)
        /// Очки VITURE не найдены в USB.
        case glassesNotFound
        /// SDK не создал дескриптор выбранного устройства.
        case deviceNotCreated(productID: Int32)
        /// SDK отказал на инициализации или старте.
        case startupFailed(String, code: Int32)
    }

    private struct FrozenPoseMonitor {
        private static let orientationAgreement = cos(0.25 * Double.pi / 180)
        private static let minimumMotionSpeed = 0.15
        private static let maximumSampleGap = 0.1
        private static let confirmationDuration = 0.5
        private static let prolongedMismatchDuration = 30.0
        private static let minimumAccumulatedMotion = 1.0
        private var reference: simd_quatd?
        private var wasStable = false
        private var referenceTime = 0.0
        private var accumulatedMotion = 0.0
        private var previousTime: Double?
        private var movingSince: Double?
        private(set) var isFrozen = false

        mutating func update(pose: ViturePose?, speed: Double, at now: Double) {
            guard let pose else {
                if !isFrozen { self = Self() }
                return
            }
            let gap = previousTime.map { now - $0 } ?? .infinity
            previousTime = now
            guard let reference, wasStable == pose.isStable,
                  abs(simd_dot(reference.vector, pose.orientation.vector)) >= Self.orientationAgreement,
                  isFrozen || (gap >= 0 && gap <= Self.maximumSampleGap) else {
                self.reference = pose.orientation
                wasStable = pose.isStable
                referenceTime = now
                accumulatedMotion = 0
                movingSince = speed >= Self.minimumMotionSpeed ? now : nil
                isFrozen = false
                return
            }
            guard !isFrozen else { return }
            if speed >= Self.minimumMotionSpeed {
                if let movingSince {
                    accumulatedMotion += gap
                    isFrozen = now - movingSince >= Self.confirmationDuration
                } else {
                    movingSince = now
                }
            } else {
                movingSince = nil
            }
            if now - referenceTime >= Self.prolongedMismatchDuration && accumulatedMotion >= Self.minimumAccumulatedMotion {
                isFrozen = true
            }
        }
    }

    /// Product id подключённых очков.
    let productID: Int32
    /// Строка продукта, если система её отдала.
    let productName: String?

    private let clock: () -> Double
    private let connectionCheck: () -> Bool
    private let startedAt: Double
    private let library: VitureLibrary
    private let device: VitureDevice
    let poseMode: ViturePoseMode
    private let nativeToHost: (Double) -> Double
    private var pendingCallback: (native: Double, host: Double, received: Double)?
    private var callbackScheduled = false
    private var callbackReady = false
    private var lastCallbackTimestamp = -Double.infinity
    private var callbackNotBefore = -Double.infinity
    struct CallbackMetrics {
        var received = 0
        var processed = 0
        var rejected = 0
        var superseded = 0
        var inertialUpdates = 0
        var rejectedIMU = 0
        var maxCallbackGap = 0.0
        var maxIMUGap = 0.0
        var maxDelivery = 0.0
        var maxQueue = 0.0
        var maxGetter = 0.0
        var maxReadWait = 0.0
    }
    private var metrics = CallbackMetrics()
    private var previousCallback: Double?
    private static let bridgeDelay = 0.010
    private static let maximumInertialStep = 0.020
    private static let maximumDeliveryAge = 0.025
    private let lock = NSLock()
    private var lastPose: ViturePose?
    private var lastSDKPose: ViturePose?
    private var lastPoseTime: Double?
    private var lastOutputTime: Double = 0
    private var positionGuard = ViturePositionGuard()
    private var frozenPose = FrozenPoseMonitor()
    private var originalFilmMode: Float?
    private var appliedFilmMode: Float?
    private var filmControlUnavailable = false
    private var stopped = false
    private var predictFailures = 0
    private var driftMeter = PoseDriftMeter()
    private var fusion = VitureOrientationFusion()
    private var horizonLevel = VitureHorizon()
    private var calibrating = false
    var isCalibrating: Bool {
        get { lock.withLock { calibrating } }
        set { lock.withLock { calibrating = newValue } }
    }
    /// С какого момента голова стоит по гироскопу: нужно для обучения нуля в темноте.
    private var gyroStillSince: Double?
    private var previousForRate: (time: Double, orientation: simd_quatd)?
    private var pollTimer: DispatchSourceTimer?
    private let pollQueue = DispatchQueue(label: "raydesk.viture.poll", qos: .userInteractive)
    private let serviceQueue = DispatchQueue(label: "raydesk.viture.connection", qos: .utility)
    private let connectionLock = NSLock()
    private var connectionTimer: DispatchSourceTimer?
    private var connected = true
    private var lastConnectionCheck = -Double.infinity
    private let settingsLock = NSLock()
    private var _usesFusion = UserDefaults.standard.bool(forKey: "vitureGyroFusion")
    private var _usesExtrapolation = UserDefaults.standard.object(forKey: "vitureExtrapolation") as? Bool ?? true

    /// Продолжать поворот гироскопом до 250 мс после потери устойчивой позы VIO.
    ///
    /// При длительном сбое доступны подтверждённые повороты из SDK.
    var usesFusion: Bool {
        get { settingsLock.withLock { _usesFusion } }
        set {
            lock.lock()
            defer { lock.unlock() }
            settingsLock.withLock { _usesFusion = newValue }
            fusion.reset()
        }
    }

    /// Предсказывать позу экстраполяцией гироскопа между отсчётами.
    ///
    /// Включено по умолчанию: между отсчётами VIO проходит больше времени, чем
    /// между кадрами, и без предсказания картинка отстаёт. Переключается пунктом
    /// меню «Очки VITURE» и флагом `vitureExtrapolation`.
    var usesExtrapolation: Bool {
        get { settingsLock.withLock { _usesExtrapolation } }
        set { settingsLock.withLock { _usesExtrapolation = newValue } }
    }

    private let angularVelocityUnit = VitureIMU.AngularVelocityUnit(rawValue: UserDefaults.standard.string(forKey: "vitureIMUAngularUnit") ?? "radians") ?? .radians
    private var imuArrivalTime = -Double.infinity
    private var imuHostTime = -Double.infinity
    private var imuSample: (acceleration: SIMD3<Double>, angularVelocity: SIMD3<Double>, time: Double)?

    /// Последний сырой IMU-отсчёт: ускорение и угловая скорость, как их отдал SDK.
    var latestIMU: (acceleration: SIMD3<Double>, angularVelocity: SIMD3<Double>, time: Double)? {
        lock.withLock { imuSample }
    }

    var diagnosticIMU: (angularVelocity: SIMD3<Double>, sampleTime: Double, nativeTime: Double, arrivalTime: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard let sample = imuSample else { return nil }
        return (sample.angularVelocity, nativeToHost(sample.time), sample.time, imuArrivalTime)
    }

    private init(library: VitureLibrary, device: VitureDevice, productID: Int32, productName: String?,
                 clock: @escaping () -> Double, connectionCheck: @escaping () -> Bool,
                 poseMode: ViturePoseMode, nativeToHost: @escaping (Double) -> Double) {
        self.clock = clock
        self.connectionCheck = connectionCheck
        startedAt = clock()
        self.library = library
        self.device = device
        self.productID = productID
        self.productName = productName
        self.poseMode = poseMode
        self.nativeToHost = nativeToHost
    }

    /// Ищет очки, загружает SDK и запускает трекинг.
    ///
    /// - Returns: готовый трекер либо `nil`, если Luma Ultra нет в системе.
    /// - Throws: `StartError`, если очки найдены, но SDK не смог их поднять.
    static func start(searchPaths: [String] = VitureLibrary.defaultSearchPaths(),
                      library: VitureLibrary? = nil, poseMode: ViturePoseMode = .polling) throws -> VitureTracker? {
        let connected = VitureUSB.connectedDevices()
        guard let found = connected.first(where: { $0.productID == 0x1104 }) else { return nil }
        let sdk: VitureLibrary
        if let library {
            sdk = library
        } else {
            do {
                sdk = try VitureLibrary.load(searchPaths: searchPaths)
                sdk.retainForProcessLifetime()
            } catch {
                throw StartError.sdkUnavailable("\(error)")
            }
        }
        guard let device = sdk.createDevice(productID: found.productID) else {
            throw StartError.deviceNotCreated(productID: found.productID)
        }
        return try start(library: sdk, device: device, productID: found.productID, productName: found.name, poseMode: poseMode)
    }

    static func start(library: VitureLibrary, device: VitureDevice, productID: Int32, productName: String?,
                      automaticallyPoll: Bool = true,
                      clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
                      connectionCheck: (() -> Bool)? = nil, poseMode: ViturePoseMode = .polling,
                      nativeToHost: @escaping (Double) -> Double = VitureNativeClock.hostTime) throws -> VitureTracker {
        var ready = false
        defer { if !ready { device.close() } }
        guard device.kind == .carina, device.setSixDegreesOfFreedom(true) else {
            throw StartError.startupFailed("setSixDegreesOfFreedom", code: -1)
        }
        let initializeCode = device.initializeCode(config: poseMode.configuration, cacheDirectory: VitureLibrary.defaultCacheDirectory())
        guard initializeCode == 0 else {
            throw StartError.startupFailed("initialize", code: initializeCode ?? -1)
        }
        guard poseMode != .callback || device.supportsNativePose else {
            throw StartError.sdkUnavailable("native GL pose API для callback недоступен")
        }
        let tracker = VitureTracker(library: library, device: device, productID: productID, productName: productName,
                                    clock: clock, connectionCheck: connectionCheck ?? { VitureUSB.connectedDevices().contains { $0.productID == productID } },
                                    poseMode: poseMode, nativeToHost: nativeToHost)
        let poseClock: ((Double) -> Void)? = poseMode == .callback ? { [weak tracker] timestamp in
            tracker?.receivePoseClock(timestamp)
        } : nil
        guard device.registerCallbacks(imu: { [weak tracker] acceleration, angularVelocity, time in
            tracker?.store(imu: acceleration, angularVelocity: angularVelocity, time: time)
        }, poseClock: poseClock) else {
            throw StartError.startupFailed("registerCallbacks", code: -1)
        }
        let startCode = device.startCode()
        guard startCode == 0 else {
            throw StartError.startupFailed("start", code: startCode ?? -1)
        }
        ready = true
        tracker.activateCallbackDelivery()
        if automaticallyPoll { tracker.startPolling() }
        return tracker
    }

    private func activateCallbackDelivery() {
        lock.lock()
        defer { lock.unlock() }
        callbackReady = true
        guard pendingCallback != nil, !callbackScheduled else { return }
        callbackScheduled = true
        pollQueue.async { [weak self] in self?.consumePoseClock() }
    }

    private func receivePoseClock(_ timestamp: Double) {
        let host = nativeToHost(timestamp)
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        guard timestamp.isFinite, host.isFinite, timestamp > lastCallbackTimestamp,
              host <= now + 0.005, host >= now - 0.25, host >= callbackNotBefore else {
            metrics.rejected += 1
            return
        }
        lastCallbackTimestamp = timestamp
        metrics.received += 1
        if let previousCallback { metrics.maxCallbackGap = max(metrics.maxCallbackGap, now - previousCallback) }
        previousCallback = now
        metrics.maxDelivery = max(metrics.maxDelivery, now - host)
        pendingCallback = (timestamp, host, now)
        guard callbackReady, !callbackScheduled else { return }
        callbackScheduled = true
        pollQueue.async { [weak self] in self?.consumePoseClock() }
    }

    private func consumePoseClock() {
        let sample = lock.withLock { () -> (native: Double, host: Double, received: Double)? in
            guard !stopped else { pendingCallback = nil; callbackScheduled = false; return nil }
            guard let sample = pendingCallback else { callbackScheduled = false; return nil }
            pendingCallback = nil
            return sample
        }
        guard let sample else { return }
        let started = clock()
        let pose = device.nativePose(at: sample.native)
        let finished = clock()
        accept(pose, at: finished, poseTime: sample.host)
        lock.lock()
        metrics.processed += 1
        metrics.maxQueue = max(metrics.maxQueue, started - sample.received)
        metrics.maxGetter = max(metrics.maxGetter, finished - started)
        let again = !stopped && pendingCallback != nil
        if !again { callbackScheduled = false }
        lock.unlock()
        if again { pollQueue.async { [weak self] in self?.consumePoseClock() } }
    }

    func takeCallbackCounts() -> CallbackMetrics {
        lock.withLock {
            defer { metrics = CallbackMetrics() }
            return metrics
        }
    }

    /// Текущая поза очков.
    ///
    /// - Parameter predictTime: на сколько вперёд предсказать позу, секунды.
    /// - Returns: поза либо `nil`, если SDK её не отдал.
    func pose(predictTime: Double = 0) -> ViturePose? {
        poseSample(predictTime: predictTime, levelHorizon: false)?.pose
    }

    var horizonCorrection: Double { lock.withLock { horizonLevel.correction } }

    func poseSample(predictTime: Double = 0, extrapolate: Bool = true, levelHorizon: Bool = true, targetTime: Double? = nil)
        -> (pose: ViturePose, predictionHorizon: Double, sampleTime: Double, maximumPredictionHorizon: Double,
            angularVelocity: SIMD3<Double>?, positionTime: Double?, inertial: Bool, angularVelocityTime: Double?)? {
        let requested = clock()
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        metrics.maxReadWait = max(metrics.maxReadWait, now - requested)
        guard !stopped, var lastPose else { return nil }
        let level = simd_quatd(angle: levelHorizon ? horizonLevel.correction : 0, axis: SIMD3(0, 0, 1))
        lastPose.orientation = lastPose.orientation * level
        let positionTime = usablePositionTime(at: now)
        let inertial = poseMode == .callback && lastOutputTime > (lastPoseTime ?? .infinity) + Self.bridgeDelay
        guard usesExtrapolation, predictTime.isFinite, predictTime >= 0, let gyro = freshGyro(at: now) else {
            return (lastPose, 0, lastOutputTime, 0, nil, positionTime, inertial, nil)
        }
        let maximumHorizon = usesFusion ? min(0.05, max(0, fusion.remainingPredictionTime(at: now))) : 0.05
        let target = targetTime.map { max(now, $0) } ?? (now + predictTime)
        let horizon = min(maximumHorizon, max(0, target - lastOutputTime))
        let rate = level.inverse.act(gyro - fusion.gyroBias)
        if !extrapolate { return (lastPose, horizon, lastOutputTime, maximumHorizon, rate, positionTime, inertial, imuHostTime) }
        return (lastPose.extrapolated(by: horizon, rate: rate), horizon, lastOutputTime + horizon, maximumHorizon, rate, positionTime, inertial, imuHostTime)
    }

    /// Запускает опрос позы в отдельном потоке.
    ///
    /// Позу нельзя спрашивать с главного потока: SDK иногда застревает на USB,
    /// а главный поток рисует кадр и держит виртуальные дисплеи — его остановка
    /// и есть «картинка тормозит» и срабатывание watchdog.
    private func startPolling() {
        let connectionTimer = DispatchSource.makeTimerSource(queue: serviceQueue)
        connectionTimer.schedule(deadline: .now(), repeating: 2)
        connectionTimer.setEventHandler { [weak self] in self?.refreshConnection(force: true) }
        self.connectionTimer = connectionTimer
        connectionTimer.resume()
        guard poseMode == .polling else { return }
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120.0)
        timer.setEventHandler { [weak self] in self?.pollOnQueue() }
        timer.resume()
        pollTimer = timer
    }

    func poll() {
        refreshConnection()
        pollQueue.sync { pollOnQueue() }
    }

    private func freshGyro(at time: Double) -> SIMD3<Double>? {
        guard time - imuArrivalTime <= 0.1, let sample = imuSample else { return nil }
        let rate = VitureIMU.radiansPerSecond(VitureIMU.bodyAngularVelocity(sample.angularVelocity), unit: angularVelocityUnit)
        guard length_squared(rate) <= 16 * 16 else { return nil }
        return rate
    }

    private func refreshConnection(force: Bool = false) {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        guard !lock.withLock({ stopped }) else { return }
        let pollTime = clock()
        if force || pollTime - lastConnectionCheck > 2 {
            lastConnectionCheck = pollTime
            let present = connectionCheck()
            lock.withLock {
                guard !stopped else { return }
                connected = present
                if !present {
                    frozenPose = FrozenPoseMonitor()
                    imuSample = nil
                }
            }
        }
    }

    private func pollOnQueue() {
        guard !lock.withLock({ stopped || !connected }) else { return }
        guard poseMode == .polling else { return }
        let pose = device.pose(predictTime: 0)
        let now = clock()
        accept(pose, at: now, poseTime: now)
    }

    private func accept(_ pose: ViturePose?, at now: Double, poseTime: Double) {
        var message: String?
        lock.lock()
        defer {
            lock.unlock()
            if let message { serviceQueue.async { log(message) } }
        }
        guard !stopped, connected else { return }
        if poseMode == .callback,
           (now - poseTime > Self.maximumDeliveryAge && pendingCallback != nil)
            || lastOutputTime - poseTime > Self.maximumDeliveryAge {
            metrics.superseded += 1
            return
        }
        let gyro = freshGyro(at: now)
        let speed = gyro.map { length($0 - fusion.gyroBias) } ?? 0
        lastSDKPose = pose
        if pose != nil {
            lastPoseTime = poseTime
        } else {
            predictFailures += 1
        }
        if let gyro, length(gyro) < 0.03 {
            if gyroStillSince == nil { gyroStillSince = now }
        } else {
            gyroStillSince = nil
        }
        let stillForBias = gyroStillSince.map { now - $0 > 2 } ?? false
        let useFusion = usesFusion
        let fusionTime = useFusion ? max(lastOutputTime, poseTime) : poseTime
        let aligned = pose?.extrapolated(by: fusionTime - poseTime, rate: gyro.map { $0 - fusion.gyroBias } ?? .zero)
        let fused = fusion.update(pose: useFusion ? aligned?.orientation : nil,
                                  stable: useFusion && pose?.isStable == true,
                                  gyro: gyro, time: fusionTime, still: stillForBias)
        guard var result = pose ?? lastPose else { return }
        if pose == nil {
            result.isStable = false
        }
        let wasHolding = positionGuard.isHolding
        result.position = positionGuard.update(pose?.position, stable: pose?.isStable == true, at: poseTime,
                                              head: pose?.orientation, angularSpeed: speed)
        if positionGuard.isHolding != wasHolding {
            message = positionGuard.isHolding
                ? "VITURE: положение 6DoF удерживается — недостоверное смещение или потеря трекинга"
                : "VITURE: положение 6DoF восстановлено без скачка сцены"
        }
        if useFusion, let fused { result.orientation = fused }
        frozenPose.update(pose: pose == nil ? nil : result, speed: speed, at: now)
        let gravity = result.isStable && gyro != nil && now - imuArrivalTime < 0.02
            ? imuSample.map { VitureIMU.bodyAcceleration($0.acceleration) } : nil
        horizonLevel.learningPaused = calibrating
        horizonLevel.observe(head: result.orientation, acceleration: gravity, speed: speed, at: now)
        if useFusion && !result.isStable, let time = fusion.lastOrientationTime {
            lastOutputTime = time
        } else if pose != nil { lastOutputTime = fusionTime }
        if let previous = previousForRate {
            let dt = now - previous.time
            if dt > 1e-6, dt < 0.5 {
                let delta = 2 * acos(min(1, abs(simd_dot(result.orientation.vector, previous.orientation.vector))))
                let yawPitch = result.orientation.yawPitch
                let roll = result.orientation.sideTilt
                driftMeter.add(time: now, yaw: yawPitch.yaw * 180 / .pi, pitch: yawPitch.pitch * 180 / .pi,
                               roll: roll * 180 / .pi, angularSpeed: delta / dt)
            }
        }
        previousForRate = (now, result.orientation)
        lastPose = result
    }

    /// Увод мира на неподвижной голове, градусы в минуту по осям; `nil`, пока окно не набрано.
    var driftPerMinute: (yaw: Double, pitch: Double, roll: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return driftMeter.driftPerMinute
    }

    /// Длительность окна измерения увода, секунды.
    var driftSpan: Double {
        lock.lock()
        defer { lock.unlock() }
        return driftMeter.measuredSpan
    }

    /// Выученный ноль гироскопа, рад/с.
    var gyroBias: SIMD3<Double> {
        lock.lock()
        defer { lock.unlock() }
        return fusion.gyroBias
    }

    /// Сколько раз SDK не отдал позу; для диагностики.
    var predictionFailureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return predictFailures
    }

    /// Возраст последней позы SDK или время ожидания первой позы, секунды.
    var poseAge: Double? {
        lock.lock()
        defer { lock.unlock() }
        return clock() - (lastPoseTime ?? max(startedAt, callbackNotBefore))
    }

    var hasUsableOrientation: Bool {
        lock.withLock {
            connected && !stopped && !frozenPose.isFrozen && lastPose != nil
                && (-0.005..<0.15).contains(clock() - lastOutputTime)
        }
    }

    /// Признак устойчивой позы SDK за последние 150 мс у активного подключённого трекера.
    var hasUsablePose: Bool {
        lock.withLock {
            guard connected, !stopped, !frozenPose.isFrozen, lastPose?.isStable == true, let lastPoseTime else { return false }
            return clock() - lastPoseTime < 0.15
        }
    }

    private func usablePositionTime(at now: Double) -> Double? {
        guard !stopped, connected, !frozenPose.isFrozen, !positionGuard.isHolding, lastPose?.isStable == true,
              let lastPoseTime, (-0.005..<0.05).contains(now - lastPoseTime) else { return nil }
        return lastPoseTime
    }

    var diagnostics: (input: ViturePose?, output: ViturePose?, positionReady: Bool, holding: Bool, outputAge: Double) {
        lock.withLock {
            let now = clock()
            return (lastSDKPose, lastPose, usablePositionTime(at: now) != nil,
                    positionGuard.isHolding, now - lastOutputTime)
        }
    }

    var shouldRestart: Bool {
        lock.withLock {
            let waitingSince = max(startedAt, callbackNotBefore)
            return !stopped && (frozenPose.isFrozen || clock() - (lastPoseTime ?? waitingSince) > (lastPoseTime == nil ? 10 : 2))
        }
    }

    private func store(imu acceleration: SIMD3<Double>, angularVelocity: SIMD3<Double>, time: Double) {
        let arrived = clock()
        let host = poseMode == .callback ? nativeToHost(time) : arrived
        lock.withLock {
            guard !stopped, connected else { return }
            guard time.isFinite, imuSample.map({ time > $0.time }) ?? true,
                  poseMode != .callback || (-0.005...Self.maximumDeliveryAge).contains(arrived - host) else {
                metrics.rejectedIMU += 1
                return
            }
            if imuArrivalTime.isFinite { metrics.maxIMUGap = max(metrics.maxIMUGap, arrived - imuArrivalTime) }
            imuSample = (acceleration, angularVelocity, time)
            imuArrivalTime = arrived
            imuHostTime = host
            guard poseMode == .callback, let lastPoseTime, host - lastPoseTime > Self.bridgeDelay,
                  host > lastOutputTime, host - lastOutputTime <= Self.maximumInertialStep, usesFusion,
                  fusion.remainingPredictionTime(at: lastOutputTime) > 0,
                  let gyro = freshGyro(at: arrived),
                  let head = fusion.update(pose: nil, stable: false, gyro: gyro, time: host),
                  let integrated = fusion.lastOrientationTime, integrated > lastOutputTime else { return }
            lastPose?.orientation = head
            lastOutputTime = integrated
            metrics.inertialUpdates += 1
        }
    }

    static func origin(for pose: ViturePose, centerYaw: Double, calibration: ViewCalibration, horizon: Double) -> ViturePose {
        let mount = ViewCalibration(pitch: calibration.pitch, roll: calibration.roll)
        let leveled = pose.orientation * simd_quatd(angle: horizon, axis: SIMD3(0, 0, 1))
        let gaze = mount.apply(to: leveled).yawPitch.yaw
        return pose.rotatedYaw(by: remainder(gaze - pose.orientation.yawPitch.yaw - centerYaw, 2 * .pi))
    }

    func resetOrigin(centerYaw: Double, calibration: ViewCalibration, completion: @escaping (Double?) -> Void = { _ in }) {
        pollQueue.async { [self] in
            let origin: ViturePose? = lock.withLock {
                guard !stopped, connected, let pose = lastSDKPose, pose.isStable,
                      let lastPoseTime, (-0.005..<0.05).contains(clock() - lastPoseTime),
                      lastOutputTime - lastPoseTime <= Self.bridgeDelay,
                      pose.position.x.isFinite, pose.position.y.isFinite, pose.position.z.isFinite else { return nil }
                return Self.origin(for: pose, centerYaw: centerYaw, calibration: calibration, horizon: horizonLevel.correction)
            }
            guard let origin, device.resetOrigin(to: origin) else {
                completion(nil)
                return
            }
            let didReset = lock.withLock {
                guard !stopped else { return false }
                fusion.reset()
                gyroStillSince = nil
                frozenPose = FrozenPoseMonitor()
                previousForRate = nil
                driftMeter = PoseDriftMeter()
                positionGuard = ViturePositionGuard()
                horizonLevel.rotateReference(by: -origin.orientation.yawPitch.yaw)
                lastPose = nil
                lastSDKPose = nil
                lastPoseTime = nil
                lastOutputTime = 0
                if poseMode == .callback {
                    pendingCallback = nil
                    callbackNotBefore = clock()
                }
                return true
            }
            if didReset { pollOnQueue() }
            completion(didReset ? origin.orientation.yawPitch.yaw : nil)
        }
    }

    var supportsFilmControl: Bool { lock.withLock { !filmControlUnavailable } }

    func setLensTint(_ darkened: Bool?) {
        pollQueue.async { [self] in
            guard !lock.withLock({ stopped || filmControlUnavailable }) else { return }
            guard let darkened else {
                restoreFilmMode()
                return
            }
            if originalFilmMode == nil {
                originalFilmMode = device.filmMode()
                guard originalFilmMode != nil else {
                    lock.withLock { filmControlUnavailable = true }
                    log("VITURE: SDK не поддерживает чтение затемнения линз")
                    return
                }
            }
            let value: Float = darkened ? 1 : 0
            guard appliedFilmMode != value else { return }
            if device.setFilmMode(value) {
                appliedFilmMode = value
            } else {
                restoreFilmMode()
                lock.withLock { filmControlUnavailable = true }
                log("VITURE: SDK отклонил переключение затемнения линз")
            }
        }
    }

    private func restoreFilmMode() {
        guard let originalFilmMode else { return }
        if device.setFilmMode(originalFilmMode) {
            self.originalFilmMode = nil
            appliedFilmMode = nil
        }
    }

    /// Останавливает опрос и освобождает SDK в его очереди; завершение вызывается после очистки.
    func stop(completion: @escaping () -> Void = {}) {
        lock.withLock {
            stopped = true
            pendingCallback = nil
            pollTimer?.cancel()
            pollTimer = nil
            connectionTimer?.cancel()
            connectionTimer = nil
        }
        pollQueue.async { [self] in
            restoreFilmMode()
            device.close()
            completion()
        }
    }

    /// `true`, если очки ещё видны в USB.
    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }
}
