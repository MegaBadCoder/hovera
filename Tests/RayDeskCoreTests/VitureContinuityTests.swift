import Foundation
import Testing
import simd
import RayDeskCore
@testable import RayDesk
@testable import VitureSDK

private final class MotionClock {
    var time = 100.0
}

extension VitureIntegrationTests {
    struct MotionContinuity {
        @Test(arguments: [25, 60, 100, 160, 250])
        func gyroBridgesMissingCallbacksAndStopsAtTheBudget(gap: Int) throws {
            let sdk = try TestVitureSDK()
            let clock = MotionClock()
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            let tracker = try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104,
                                                  productName: "test", automaticallyPoll: false, clock: { clock.time },
                                                  connectionCheck: { true }, poseMode: .callback, nativeToHost: { $0 - 1000 })
            defer {
                let done = DispatchSemaphore(value: 0)
                tracker.stop { done.signal() }
                #expect(done.wait(timeout: .now() + 2) == .success)
            }
            tracker.usesFusion = true
            tracker.usesExtrapolation = true
            let emit = sdk.symbol("test_emit_pose", as: (@convention(c) (Double) -> Void).self)
            let angle = sdk.symbol("test_native_angle", as: (@convention(c) (Float) -> Void).self)
            let imu = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let source = ReprojectionPoseSource.viture(tracker, clock: { clock.time }, useIMUPrediction: true)
            let calibration = ViewCalibration(yaw: 0.1, pitch: 0.07, roll: -0.02)
            var prediction = DisplayPrediction()
            var frame = 0
            var worst = 0.0
            for i in 0...400 {
                let t = Double(i) / 1000
                clock.time = 100 + t
                imu(1.6, 1000 + clock.time)
                if i == 0 || i >= gap && i <= gap + 30 {
                    angle(Float(t * 1.6))
                    emit(clock.time + 1000)
                    tracker.poll()
                }
                let sample = try #require(tracker.poseSample(predictTime: 0.025))
                let limit = i < gap ? 0.25 : Double(gap + 30) / 1000 + 0.25
                let expected = min(limit, t + 0.025) * 1.6
                worst = max(worst, abs(sample.pose.orientation.yawPitch.yaw - expected))
                if i == frame * 1000 / 120 {
                    let read = 100 + Double(frame) / 120
                    clock.time = read
                    let raw = try #require(source.sample(read + 0.025))
                    if t > 0.02 && i < gap {
                        #expect(!raw.isStable)
                        #expect(raw.canPredictScanout)
                    }
                    let rate = raw.bodyAngularVelocity.map {
                        calibration.apply(toAngularVelocity: $0, head: raw.orientation)
                    }
                    let head = prediction.predict(calibration.apply(to: raw.orientation), at: read, sampleTime: raw.sampleTime,
                                                  horizon: raw.horizon, smoothing: false, worldAngularVelocity: rate, viture: true)
                    let truth = calibration.apply(to: yawPitchQuat(yaw: 1.6 * min(limit, read - 100 + 0.025), pitch: 0))
                    worst = max(worst, 2 * acos(min(1, abs(simd_dot(head.vector, truth.vector)))))
                    frame += 1
                }
                if i == 155 && i < gap {
                    #expect(!tracker.hasUsablePose)
                    #expect(tracker.hasUsableOrientation)
                    #expect(sample.positionTime == nil)
                }
            }
            #expect(frame == 49)
            #expect(tracker.takeCallbackCounts().inertialUpdates > 0)
            #expect(worst < 0.002)
        }

        @Test func lateGetterCannotRollBackGyroOrMoveTheOrigin() throws {
            let sdk = try TestVitureSDK()
            let clock = MotionClock()
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            let tracker = try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104,
                                                  productName: "test", automaticallyPoll: false, clock: { clock.time },
                                                  connectionCheck: { true }, poseMode: .callback, nativeToHost: { $0 })
            let release = sdk.symbol("test_release_pose", as: (@convention(c) () -> Void).self)
            defer {
                release()
                let done = DispatchSemaphore(value: 0)
                tracker.stop { done.signal() }
                #expect(done.wait(timeout: .now() + 2) == .success)
            }
            tracker.usesFusion = true
            tracker.usesExtrapolation = false
            let emit = sdk.symbol("test_emit_pose", as: (@convention(c) (Double) -> Void).self)
            let imu = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            emit(clock.time)
            tracker.poll()
            sdk.symbol("test_block_next_pose", as: (@convention(c) () -> Void).self)()
            clock.time += 0.001
            emit(clock.time)
            try #require(sdk.symbol("test_wait_for_pose", as: (@convention(c) () -> Int32).self)() == 0)
            for step in 1...160 {
                clock.time = 100 + Double(step) / 1000
                imu(1, clock.time)
            }
            let bridged = try #require(tracker.poseSample())
            #expect(bridged.inertial)
            #expect(abs(bridged.pose.orientation.yawPitch.yaw - 0.16) < 1e-6)
            #expect(bridged.positionTime == nil)
            release()
            tracker.poll()
            let after = try #require(tracker.poseSample())
            #expect(after.sampleTime == bridged.sampleTime)
            #expect(after.pose.orientation == bridged.pose.orientation)
            let counts = tracker.takeCallbackCounts()
            #expect(counts.superseded == 1)
            #expect(counts.maxGetter > 0.15)
            let done = DispatchSemaphore(value: 0)
            tracker.resetOrigin(centerYaw: 0, calibration: .init()) { result in
                #expect(result == nil)
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 2) == .success)
        }
    }
}

@Test func noIntentionalDrainDuringASlowTurn() {
    let pacer = PresentationFramePacer(refreshPeriod: 1 / 120)
    for step in 0...480 {
        let t = Double(step) / 120
        pacer.updateMotion(yawPitchQuat(yaw: 0.25 * t, pitch: 0), at: t, stable: true)
        _ = pacer.consumeDrain(at: t)
        pacer.observe(renderStart: t - 0.025, presented: t, now: t)
    }
    #expect(pacer.snapshot.skipped == 0)
}

@Test func moderateRelocalizationAfterLongLossDoesNotMoveSixDof() {
    var guardrail = ViturePositionGuard()
    _ = guardrail.update(.zero, stable: true, at: 0)
    _ = guardrail.update(nil, stable: false, at: 0.01)
    for step in 0...120 {
        _ = guardrail.update(SIMD3(0.13, 0, 0), stable: true, at: 2 + Double(step) / 120)
    }
    #expect(!guardrail.isHolding)
    let next = guardrail.update(SIMD3(0.14, 0, 0), stable: true, at: 3.01)
    #expect(abs(next.x - 0.01) < 1e-6)
}

@Test(arguments: [120, 1000])
func heldAndNoisyPositionsDoNotCreateParallax(rate: Int) {
    var scene = VitureScenePosition()
    _ = scene.update(.zero, sampleTime: 0, horizon: 0.025, enabled: true)
    var peak = 0.0
    for step in 1...120 {
        let p = SIMD3<Double>(step.isMultiple(of: 2) ? 0.0007 : -0.0007, 0, 0)
        let shown = scene.update(p, sampleTime: Double(step) / Double(rate), horizon: 0.025, enabled: true)
        peak = max(peak, length(shown))
    }
    #expect(peak < 0.0005)
    let held = scene.update(SIMD3(0.02, 0, 0), sampleTime: nil, horizon: 0.025, enabled: true)
    #expect(length(held) < 0.0005)
}

@Test(arguments: [60, 100, 160, 250])
func steadyVitureDisplayWithBothSourcesMissing(gap: Int) {
    var display = DisplayPrediction()
    var fusion = VitureOrientationFusion()
    var input = yawPitchQuat(yaw: 0, pitch: 0)
    var previous = 0.0
    var minimumStep = 0.0
    var maximumStep = 0.0
    for index in 0...120 {
        let t = Double(index) / 120
        let sample = t * 1000 < Double(gap) ? 0 : t
        let age = t - sample
        if sample == t {
            let head = yawPitchQuat(yaw: 1.6 * t, pitch: 0)
            input = fusion.update(pose: head, stable: true, gyro: SIMD3(0, 1.6, 0), time: t) ?? input
        }
        let fresh = age < 0.1
        let output = display.predict(input, at: t, sampleTime: sample,
                                     horizon: fresh ? min(0.05, 0.025 + age) : 0,
                                     smoothing: false, worldAngularVelocity: fresh ? SIMD3(0, 1.6, 0) : nil,
                                     viture: true)
        let yaw = output.yawPitch.yaw
        if index > 0 {
            minimumStep = min(minimumStep, yaw - previous)
            maximumStep = max(maximumStep, yaw - previous)
        }
        if !fresh { #expect(display.predictionAngularVelocity == .zero) }
        previous = yaw
    }
    #expect(minimumStep > -0.00001)
    #expect(maximumStep < 0.025)
    #expect(abs(previous - 1.64) < 0.001)
}

@Test func steadyVitureRecoveryDoesNotTrustARelocalizationAtConstantRate() throws {
    var fusion = VitureOrientationFusion()
    let rate = SIMD3<Double>(0, 1.6, 0)
    _ = fusion.update(pose: yawPitchQuat(yaw: 0, pitch: 0), stable: true, gyro: rate, time: 0)
    let recovery = fusion.update(pose: yawPitchQuat(yaw: -1.2, pitch: 0), stable: true, gyro: rate, time: 0.16)
    let jumped = try #require(recovery)
    #expect(abs(jumped.yawPitch.yaw) < 0.03)
    let stationary = fusion.update(pose: yawPitchQuat(yaw: -1.2, pitch: 0), stable: true, gyro: .zero, time: 0.168)
    let stopped = try #require(stationary)
    #expect(abs(stopped.yawPitch.yaw - jumped.yawPitch.yaw) < 0.001)
}

@Test(arguments: [0.025, 1.0 / 30])
func steadyVitureReversalsReducePredictionError(horizon: Double) {
    var display = DisplayPrediction()
    let amplitude = 20 * Double.pi / 180
    let frequency = 2 * Double.pi
    var squaredError = 0.0
    var baseline = 0.0
    var peak = 0.0
    var previousError = 0.0
    var worstStepError = 0.0
    for i in 0...240 {
        let t = Double(i) / 120
        let angle = amplitude * sin(frequency * t)
        let rate = frequency * amplitude * cos(frequency * t)
        let truth = amplitude * sin(frequency * (t + horizon))
        let q = display.predict(yawPitchQuat(yaw: angle, pitch: 0), at: t, sampleTime: t,
                                horizon: horizon, smoothing: false, worldAngularVelocity: SIMD3(0, rate, 0), viture: true)
        let error = q.yawPitch.yaw - truth
        if i > 0 { worstStepError = max(worstStepError, abs(error - previousError)) }
        previousError = error
        let linearError = angle + rate * horizon - truth
        squaredError += error * error
        baseline += linearError * linearError
        peak = max(peak, abs(q.yawPitch.yaw))
    }
    #expect(squaredError < 0.4 * baseline)
    #expect(peak < amplitude + 0.002)
    #expect(worstStepError < 0.0005)
}

@Test func steadyViturePacingRespectsPureTranslation() {
    let pacer = PresentationFramePacer(refreshPeriod: 1 / 120)
    var sync = RestPresentationController()
    let head = yawPitchQuat(yaw: 0, pitch: 0)
    for i in -120..<0 {
        _ = sync.filter(head, motion: head, at: Double(i) / 120, restSmoothing: false, adaptiveVSync: true,
                        stable: true, strength: .strong, tolerance: 16)
    }
    #expect(!sync.displaySyncEnabled)
    for i in 0...120 {
        let t = Double(i) / 120
        let position = SIMD3(0.12 * t, 0, 0)
        _ = sync.filter(head, motion: head, at: t, restSmoothing: false, adaptiveVSync: true,
                        stable: true, strength: .strong, tolerance: 16, position: position)
        if i > 2 { #expect(sync.displaySyncEnabled) }
        pacer.updateMotion(head, at: t, stable: true, position: position)
        _ = pacer.consumeDrain(at: t)
        pacer.observe(renderStart: t - 0.025, presented: t, now: t)
    }
    #expect(pacer.snapshot.skipped == 0)
}
