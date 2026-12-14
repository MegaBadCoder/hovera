import MetalKit
import RayDeskCore
import simd

struct ReprojectionIMUSample {
    let angularVelocity: SIMD3<Double>
    let sampleTime: Double?
    let nativeTime: Double?
    let arrivalTime: Double?
}

struct ReprojectionPose {
    let orientation: simd_quatd
    let horizon: Double
    let isStable: Bool
    let sampleTime: Double?
    let maximumPredictionHorizon: Double
    let imu: ReprojectionIMUSample?
    let bodyAngularVelocity: SIMD3<Double>?
    let angularVelocityTime: Double?
    var canPredictScanout: Bool { isStable || bodyAngularVelocity != nil }

    init(orientation: simd_quatd, horizon: Double, isStable: Bool = true, sampleTime: Double? = nil,
         maximumPredictionHorizon: Double = 0, imu: ReprojectionIMUSample? = nil,
         bodyAngularVelocity: SIMD3<Double>? = nil, angularVelocityTime: Double? = nil) {
        self.orientation = orientation
        self.horizon = horizon
        self.isStable = isStable
        self.sampleTime = sampleTime
        self.maximumPredictionHorizon = maximumPredictionHorizon
        self.imu = imu
        self.bodyAngularVelocity = bodyAngularVelocity
        self.angularVelocityTime = angularVelocityTime
    }
}

struct ReprojectionPoseSource {
    static let usesVitureIMUPrediction = ProcessInfo.processInfo.environment["HOVERA_VITURE_IMU_PREDICTION"] == "1"
    static let usesRayNeoIMUPrediction = ProcessInfo.processInfo.environment["HOVERA_RAYNEO_IMU_PREDICTION"] == "1"

    static func usesIMUPrediction(for family: GlassesDisplayFamily?) -> Bool {
        switch family {
        case .some(.viture): usesVitureIMUPrediction
        case .some(.rayNeo): usesRayNeoIMUPrediction
        case .none: false
        }
    }

    let external: Bool
    let predictsFromOrientation: Bool
    let sample: (Double) -> ReprojectionPose?

    init(external: Bool, predictsFromOrientation: Bool = false,
         sample: @escaping (Double) -> ReprojectionPose?) {
        self.external = external
        self.predictsFromOrientation = predictsFromOrientation
        self.sample = sample
    }

    static func viture(_ tracker: VitureTracker, clock: @escaping () -> Double = CACurrentMediaTime,
                       useIMUPrediction: Bool = usesVitureIMUPrediction) -> Self {
        Self(external: true, predictsFromOrientation: true) { [weak tracker] time in
            guard let tracker else { return nil }
            guard let pose = tracker.poseSample(extrapolate: false, targetTime: time) else { return nil }
            let recent = (-0.005..<0.1).contains(clock() - pose.sampleTime)
            let imu = CompensationTrace.active == nil ? nil : tracker.diagnosticIMU
            return ReprojectionPose(orientation: pose.pose.orientation, horizon: pose.predictionHorizon,
                                    isStable: pose.pose.isStable && recent && !pose.inertial, sampleTime: pose.sampleTime,
                                    maximumPredictionHorizon: pose.maximumPredictionHorizon,
                                    imu: imu.map { ReprojectionIMUSample(angularVelocity: $0.angularVelocity, sampleTime: $0.sampleTime,
                                                                       nativeTime: $0.nativeTime, arrivalTime: $0.arrivalTime) },
                                    bodyAngularVelocity: useIMUPrediction && (pose.pose.isStable || pose.inertial) && recent ? pose.angularVelocity : nil,
                                    angularVelocityTime: pose.angularVelocityTime)
        }
    }

    static func rayNeo(_ filter: OrientationFilter, bias: Double, limit: Double, fallback: Double,
                       useIMUPrediction: Bool = usesRayNeoIMUPrediction) -> Self {
        Self(external: false, predictsFromOrientation: true) { time in
            let pose = filter.prediction(at: time, bias: bias, limit: limit, fallback: fallback, extrapolate: false)
            let recent = pose.sampleTime.map { (-0.005..<0.1).contains(time - $0) } ?? false
            return ReprojectionPose(orientation: pose.orientation, horizon: pose.horizon,
                                    isStable: pose.isReady && recent, sampleTime: pose.sampleTime,
                                    maximumPredictionHorizon: max(0, limit),
                                    imu: ReprojectionIMUSample(angularVelocity: pose.angularVelocity, sampleTime: pose.sampleTime,
                                                              nativeTime: nil, arrivalTime: nil),
                                    bodyAngularVelocity: useIMUPrediction && pose.isReady && recent ? pose.angularVelocity : nil)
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
    let adaptiveVSync: Bool
    let restSmoothing: Bool
    let restTolerance: Double
    let restStrength: RestStabilizationStrength
    let indicatorYaw: Double?
    let epoch: Int
    let created: Double
    var scanoutEnabled = true
    var scanoutBottomToTop = false
}

typealias ReprojectionFramePool = CompletedFramePool<RotationalCompositor.Target, ReprojectionFrame>

extension RotationalReprojection {
    var coversDisplayCorners: Bool {
        textureCoordinate(at: SIMD2(0, 0)) != nil && textureCoordinate(at: SIMD2(1, 0)) != nil
            && textureCoordinate(at: SIMD2(0, 1)) != nil && textureCoordinate(at: SIMD2(1, 1)) != nil
    }
}

final class AsyncReprojection: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    static let maximumDrawableCount = 2
    let timings = FrameTimeline(capacity: 240)

    struct State {
        var presented = 0
        var submitted = 0
        var reused = 0
        var failed = 0
        var dropped = 0
        var uncoveredFrames = 0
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
        var submittedEpoch = -1
        var error: String?
        var adaptiveVSync = false
        var displaySyncEnabled = true
        var presentedDisplaySyncEnabled = true
        var syncSwitches = 0
        var sampleTime = 0.0
        var poseTargetTime = 0.0
        var restPhase: RestStabilizationPhase = .waiting
        var restStabilizing = false
        var restCorrection = 0.0
        var scanoutDuration = 0.0
        var scanoutEndTargetTime = 0.0
        var scanoutBottomToTop = false
        var scanoutAngle = 0.0
        var receivedUpdates = 0
        var blockedUpdates = 0
        var missingSceneUpdates = 0
        var sizeMismatchUpdates = 0
        var retiredUpdates = 0
        var maximumUpdateGap = 0.0
        var lastUpdateTime: Double?
        var outstandingGPUCommands = 0
        var pacing: PresentationFramePacer.Snapshot?
        var preferredFrameLatency: Float = 2

        func sceneTarget(at now: Double, refreshPeriod: Double, scanout: Bool) -> Double? {
            let delay = (poseTargetTime >= sampleTime ? poseTargetTime : lastPresentedTime) - sampleTime
            guard external, refreshPeriod.isFinite, refreshPeriod > 0,
                  (0..<0.1).contains(now - lastPresentedTime), (0..<0.05).contains(delay) else { return nil }
            return now + delay + refreshPeriod * (scanout ? 1.5 : 1)
        }

        func sceneOrientation(at now: Double, refreshPeriod: Double, scanout: Bool,
                              source: ReprojectionPoseSource, calibration: ViewCalibration) -> simd_quatd? {
            guard source.external, source.predictsFromOrientation,
                  let target = sceneTarget(at: now, refreshPeriod: refreshPeriod, scanout: scanout) else { return nil }
            guard let pose = source.sample(target), pose.isStable, let rate = pose.bodyAngularVelocity,
                  pose.horizon > 0, pose.horizon <= pose.maximumPredictionHorizon else { return nil }
            let speed = length(rate)
            guard speed.isFinite, speed > 1e-6 else { return nil }
            let turn = simd_quatd(angle: speed * pose.horizon, axis: rate / speed)
            return calibration.apply(to: simd_normalize(pose.orientation * turn))
        }
    }

    private let queue: MTLCommandQueue
    private let restIndicator: RestStatusIndicator
    private let compositor: RotationalCompositor
    private let lock = NSLock()
    private let submissionLock = NSLock()
    private var pool: ReprojectionFramePool?
    private var state = State()
    private var cadence = PresentationCadence()
    private var runLoop: CFRunLoop?
    private var stopping = false
    private var thread: Thread?
    private let stopped = DispatchSemaphore(value: 0)
    private var stabilizer = OrientationStabilizer.worldLocked
    private var worldLockPrediction = DisplayPrediction()
    private var restPresentation = RestPresentationController()
    private var presentationClock = AdaptivePresentationClock()
    private(set) var presentationPacer = PresentationFramePacer(refreshPeriod: 1 / 120)
    private var presentationRefreshPeriod = 1.0 / 120
    private weak var outputLayer: CAMetalLayer?
    private var originalDisplaySyncEnabled = true
    private var originalMaximumDrawableCount = 3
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
        restIndicator = try RestStatusIndicator(device: device, pixelFormat: pixelFormat)
        super.init()
    }

    var snapshot: State {
        lock.lock()
        defer { lock.unlock() }
        var result = state
        result.outstandingGPUCommands = inFlight
        return result
    }

    func takeCadence() -> PresentationCadence.Interval {
        lock.withLock { cadence.takeInterval() }
    }

    static func observePresentation(clock: AdaptivePresentationClock, pacer: PresentationFramePacer,
                                    now: Double, displayTarget: Double, presented: Double,
                                    synchronized: Bool, adaptiveVSync: Bool) -> PresentationFramePacer.Snapshot? {
        clock.observe(now: now, displayTarget: displayTarget, presented: presented, synchronized: synchronized)
        if adaptiveVSync {
            pacer.observe(renderStart: now, presented: presented, now: CACurrentMediaTime())
            return pacer.snapshot
        }
        return nil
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

    func start(layer: CAMetalLayer, framesPerSecond: Int, refreshPeriod: Double? = nil, family: GlassesDisplayFamily? = nil) {
        precondition(thread == nil)
        outputLayer = layer
        originalDisplaySyncEnabled = layer.displaySyncEnabled
        originalMaximumDrawableCount = layer.maximumDrawableCount
        layer.maximumDrawableCount = Self.maximumDrawableCount
        presentationRefreshPeriod = refreshPeriod ?? 1 / Double(max(1, framesPerSecond))
        precondition(presentationRefreshPeriod.isFinite && presentationRefreshPeriod > 0)
        presentationPacer = PresentationFramePacer(refreshPeriod: presentationRefreshPeriod)
        let latency: Float = family == .viture && framesPerSecond <= 120 ? 1 : 2
        lock.withLock { state.preferredFrameLatency = latency }
        let thread = Thread { [self] in
            autoreleasepool {
                let link = CAMetalDisplayLink(metalLayer: layer)
                link.preferredFrameLatency = latency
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
                setDisplaySyncEnabled(originalDisplaySyncEnabled)
                layer.maximumDrawableCount = originalMaximumDrawableCount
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

    func drainPresentationIfNeeded(_ read: ReprojectionFramePool.Read, from pool: ReprojectionFramePool,
                                   motion: simd_quatd, at time: Double, stable: Bool, enabled: Bool) -> Bool {
        presentationPacer.updateMotion(motion, at: time, stable: enabled && stable, position: read.metadata.position)
        let skipped = presentationPacer.consumeDrain(at: time)
        let pacing = presentationPacer.snapshot
        lock.lock()
        state.pacing = pacing
        lock.unlock()
        if skipped { pool.release(read) }
        return skipped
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
            let arrived = CACurrentMediaTime()
            lock.lock()
            let currentPool = pool
            let canSubmit = !stopping && inFlight < 2
            state.receivedUpdates += 1
            if let previous = state.lastUpdateTime { state.maximumUpdateGap = max(state.maximumUpdateGap, arrived - previous) }
            state.lastUpdateTime = arrived
            if !canSubmit { state.blockedUpdates += 1 }
            lock.unlock()
            guard canSubmit else { return }
            guard let currentPool, let read = currentPool.acquire() else {
                lock.withLock { state.missingSceneUpdates += 1 }
                setDisplaySyncEnabled(snapshot.adaptiveVSync ? true : originalDisplaySyncEnabled)
                return
            }
            let target = read.resource
            let texture = update.drawable.texture
            guard target.displaySize == SIMD2(texture.width, texture.height) else {
                lock.withLock { state.sizeMismatchUpdates += 1 }
                currentPool.release(read)
                setDisplaySyncEnabled(snapshot.adaptiveVSync ? true : originalDisplaySyncEnabled)
                return
            }
            let frame = read.metadata
            let now = CACurrentMediaTime()
            if epoch != frame.epoch {
                epoch = frame.epoch
                stabilizer = .worldLocked
                worldLockPrediction = DisplayPrediction()
                restPresentation = RestPresentationController()
                presentationClock = AdaptivePresentationClock(refreshPeriod: frame.source.external ? presentationRefreshPeriod : nil)
                presentationPacer = PresentationFramePacer(refreshPeriod: presentationRefreshPeriod)
                lastSampleTime = nil
                lastOrientation = nil
                lastSequence = -1
            }
            let frameClock = presentationClock
            let framePacer = presentationPacer
            let synchronizedTarget = max(now, update.targetPresentationTimestamp)
            var poseTargetTime = frame.adaptiveVSync ? now
                : frameClock.targetTime(now: now, displayTarget: synchronizedTarget, synchronized: originalDisplaySyncEnabled)
            var pose = frame.worldLocked ? frame.source.sample(poseTargetTime) : nil
            var head = frame.orientation
            var rawHead = head
            var trustedWorldRate: SIMD3<Double>?
            if frame.worldLocked {
                if let pose { lastOrientation = frame.calibration.apply(to: pose.orientation) }
                head = lastOrientation ?? frame.orientation
                let motionHead = head
                if drainPresentationIfNeeded(read, from: currentPool, motion: motionHead, at: now,
                                              stable: pose?.isStable == true, enabled: frame.adaptiveVSync) { return }
                if frame.adaptiveVSync {
                    _ = restPresentation.filter(head, motion: motionHead, at: now,
                                                restSmoothing: frame.restSmoothing, adaptiveVSync: true,
                                                stable: pose?.isStable == true, strength: frame.restStrength,
                                                tolerance: frame.restTolerance, position: frame.source.external ? frame.position : .zero)
                    poseTargetTime = frameClock.targetTime(now: now, displayTarget: synchronizedTarget,
                                                          synchronized: restPresentation.displaySyncEnabled)
                    if let outputPose = frame.source.sample(poseTargetTime) {
                        pose = outputPose
                        head = frame.calibration.apply(to: outputPose.orientation)
                        lastOrientation = head
                    }
                }
                rawHead = head
                if frame.source.predictsFromOrientation {
                    trustedWorldRate = pose.flatMap { sample in
                        sample.bodyAngularVelocity.map { frame.calibration.apply(toAngularVelocity: $0, head: sample.orientation) }
                    }
                    head = worldLockPrediction.predict(head, at: now, sampleTime: pose?.sampleTime, horizon: pose?.horizon ?? 0,
                                                       smoothing: frame.smoothing, worldAngularVelocity: trustedWorldRate,
                                                       viture: frame.source.external, angularVelocityTime: pose?.angularVelocityTime)
                } else if frame.smoothing && !frame.adaptiveVSync {
                    let dt = lastSampleTime.map { now - $0 } ?? 0
                    if dt > 0.1 { stabilizer = .worldLocked }
                    head = stabilizer.filter(head, dt: dt)
                }
                if !frame.adaptiveVSync {
                    head = restPresentation.filter(head, motion: motionHead, at: now,
                                                   restSmoothing: frame.restSmoothing, adaptiveVSync: false,
                                                   stable: pose?.isStable == true, strength: frame.restStrength,
                                                   tolerance: frame.restTolerance)
                }
            } else {
                presentationPacer.updateMotion(head, at: now, stable: false)
            }
            lastSampleTime = now
            let adaptiveVSync = frame.worldLocked && frame.adaptiveVSync
            let requestedDisplaySync = adaptiveVSync ? restPresentation.displaySyncEnabled : originalDisplaySyncEnabled
            let scanout = ScanoutPrediction(reference: head, angularVelocity: worldLockPrediction.predictionAngularVelocity,
                                             duration: presentationRefreshPeriod,
                                             maximumAdditionalTime: (pose?.maximumPredictionHorizon ?? 0) - (pose?.horizon ?? 0),
                                             enabled: frame.scanoutEnabled && frame.worldLocked && frame.source.predictsFromOrientation && pose?.canPredictScanout == true,
                                             bottomToTop: frame.scanoutBottomToTop)
            let warp = RotationalReprojection(scene: frame.orientation, displayTop: scanout.top, displayBottom: scanout.bottom,
                                             verticalFOV: frame.verticalFOV,
                                             aspect: Float(target.displaySize.x) / Float(target.displaySize.y),
                                             overscan: target.overscan)
            guard let command = queue.makeCommandBuffer() else {
                currentPool.release(read)
                recordFailure("command buffer allocation")
                return
            }
            let restPhase: RestStabilizationPhase = frame.worldLocked ? restPresentation.phase : .disabled
            do {
                try compositor.encode(warp, source: target.color, destination: texture, commandBuffer: command)
                if let yaw = frame.indicatorYaw {
                    try restIndicator.encode(phase: restPhase, strength: frame.restStrength, adaptiveSync: adaptiveVSync ? restPresentation.displaySyncEnabled : nil, head: head,
                                             position: frame.position, anchorYaw: yaw, verticalFOV: frame.verticalFOV,
                                             destination: texture, commandBuffer: command)
                }
            } catch {
                currentPool.release(read)
                recordFailure(String(describing: error))
                return
            }
            let age = now - frame.created
            let angle = 2 * acos(min(1, abs(simd_dot(frame.orientation.vector, head.vector))))
            let displayHead = head
            let covered = warp.coversDisplayCorners
            let angularSpeed = frame.worldLocked ? length(worldLockPrediction.predictionAngularVelocity) : 0
            let scanoutAngle = angularSpeed * scanout.duration
            let restStabilizing = frame.worldLocked && restPresentation.isSmoothing
            let restCorrection = frame.worldLocked ? restPresentation.correctionRadians : 0
            let accepted = submit(using: currentPool) {
                setDisplaySyncEnabled(requestedDisplaySync)
                let submittedDisplaySync = outputLayer?.displaySyncEnabled ?? requestedDisplaySync
                let timingID = timings.begin(cpuStart: now, committed: CACurrentMediaTime(),
                                             sourceTime: pose?.sampleTime, synchronized: submittedDisplaySync)
                let trace = CompensationTrace.active
                let traceValues = trace.map { _ -> [Double] in
                    var values: [Double] = [now, pose?.sampleTime ?? .nan, poseTargetTime,
                                  pose?.horizon ?? 0, pose?.maximumPredictionHorizon ?? 0,
                                  pose?.isStable == true ? 1 : 0, Double(frame.epoch),
                                  submittedDisplaySync ? 1 : 0, adaptiveVSync ? 1 : 0,
                                  restStabilizing ? 1 : 0, restCorrection, scanout.duration,
                                  frame.scanoutBottomToTop ? 1 : 0, Double(frame.verticalFOV),
                                  Double(target.displaySize.x), Double(target.displaySize.y),
                                  frame.position.x, frame.position.y, frame.position.z]
                    for quaternion in [rawHead, displayHead, scanout.top, scanout.bottom] {
                        values.append(contentsOf: [quaternion.vector.x, quaternion.vector.y, quaternion.vector.z, quaternion.vector.w])
                    }
                    let omega = worldLockPrediction.predictionAngularVelocity
                    values.append(contentsOf: [omega.x, omega.y, omega.z, frame.created])
                    let imu = pose?.imu
                    values.append(contentsOf: [imu?.angularVelocity.x ?? .nan, imu?.angularVelocity.y ?? .nan,
                                               imu?.angularVelocity.z ?? .nan, imu?.sampleTime ?? .nan,
                                               imu?.nativeTime ?? .nan, imu?.arrivalTime ?? .nan])
                    values.append(trustedWorldRate == nil ? 0 : 1)
                    return values
                }
                lock.lock()
                state.adaptiveVSync = adaptiveVSync
                state.submittedEpoch = frame.epoch
                inFlight += 1
                state.submitted += 1
                if lastSequence == read.ticket.sequence { state.reused += 1 }
                state.frameAge = age
                state.maximumFrameAge = max(state.maximumFrameAge, age)
                lock.unlock()
                lastSequence = read.ticket.sequence
                command.addCompletedHandler { [self] command in
                    currentPool.release(read)
                    timings.completed(timingID, gpuStart: command.gpuStartTime, gpuEnd: command.gpuEndTime)
                    lock.lock()
                    inFlight -= 1
                    if command.status == .error {
                        state.failed += 1
                        state.error = command.error?.localizedDescription ?? "GPU command failed"
                    }
                    lock.unlock()
                }
                let deadline = update.targetTimestamp
                let submittedLate = deadline > 0 && CACurrentMediaTime() > deadline
                update.drawable.addPresentedHandler { [self] drawable in
                    timings.presented(timingID, at: drawable.presentedTime)
                    if let trace, let traceValues {
                        trace.record(traceValues + [drawable.presentedTime])
                    }
                    lock.lock()
                    defer { lock.unlock() }
                    let time = drawable.presentedTime
                    if pool === currentPool, state.submittedEpoch == frame.epoch {
                        cadence.observe(presented: time, target: poseTargetTime, period: presentationRefreshPeriod,
                                        angularSpeed: angularSpeed, submittedLate: submittedLate)
                    }
                    guard time > 0 else { state.dropped += 1; return }
                    guard pool === currentPool else { return }
                    guard state.submittedEpoch == frame.epoch else { return }
                    if let pacing = Self.observePresentation(clock: frameClock, pacer: framePacer,
                                                            now: now, displayTarget: synchronizedTarget, presented: time,
                                                            synchronized: submittedDisplaySync, adaptiveVSync: adaptiveVSync) {
                        state.pacing = pacing
                    }
                    state.presented += 1
                    if !covered { state.uncoveredFrames += 1 }
                    guard time > state.lastPresentedTime else { return }
                    if state.lastPresentedTime > 0 {
                        state.maximumPresentGap = max(state.maximumPresentGap, time - state.lastPresentedTime)
                    }
                    state.lastPresentedTime = time
                    state.orientation = displayHead
                    state.position = frame.position
                    state.presentedDisplaySyncEnabled = submittedDisplaySync
                    state.sampleTime = now
                    state.poseTargetTime = poseTargetTime
                    state.scanoutDuration = scanout.duration
                    state.scanoutEndTargetTime = poseTargetTime + scanout.duration
                    state.scanoutBottomToTop = frame.scanoutBottomToTop
                    state.scanoutAngle = scanoutAngle
                    state.horizon = pose?.horizon ?? 0
                    state.angle = angle
                    state.external = frame.source.external
                    state.epoch = frame.epoch
                    state.restPhase = restPhase
                    state.restStabilizing = restStabilizing
                    state.restCorrection = restCorrection
                }
                command.present(update.drawable)
                command.commit()
            }
            if !accepted {
                currentPool.release(read)
                lock.withLock { state.retiredUpdates += 1 }
            }
        }
    }

    private func setDisplaySyncEnabled(_ enabled: Bool) {
        guard let outputLayer else { return }
        let changed = outputLayer.displaySyncEnabled != enabled
        if changed { outputLayer.displaySyncEnabled = enabled }
        lock.lock()
        state.displaySyncEnabled = outputLayer.displaySyncEnabled
        if changed { state.syncSwitches += 1 }
        lock.unlock()
    }

    private func recordFailure(_ message: String) {
        lock.lock()
        state.failed += 1
        state.error = message
        lock.unlock()
    }
}
