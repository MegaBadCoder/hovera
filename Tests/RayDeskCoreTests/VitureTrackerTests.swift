import Foundation
import Testing
import simd
@testable import RayDesk
@testable import VitureSDK

private final class SharedTracker: @unchecked Sendable {
    let value: VitureTracker
    init(_ value: VitureTracker) { self.value = value }
}

private final class TrackerClock {
    var time = 100.0
}

extension VitureIntegrationTests {
    struct Tracker {
        private func start(_ sdk: TestVitureSDK, _ clock: TrackerClock, connected: @escaping () -> Bool = { true }) throws -> VitureTracker {
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            return try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104, productName: "test", automaticallyPoll: false, clock: { clock.time }, connectionCheck: connected)
        }

        private func stop(_ tracker: VitureTracker) {
            let done = DispatchSemaphore(value: 0)
            tracker.stop { done.signal() }
            #expect(done.wait(timeout: .now() + 2) == .success)
        }

        @Test func stableSDKTeleportDoesNotReachRenderedPosition() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = false
            for _ in 0..<120 {
                clock.time += 1.0 / 120
                tracker.poll()
            }
            let setPosition = sdk.symbol("test_pose_position", as: (@convention(c) (Float, Float, Float) -> Void).self)
            setPosition(-2.34, -5.36, -6.76)
            clock.time += 1.0 / 120
            tracker.poll()
            let rejected = try #require(tracker.pose())
            #expect(rejected.position == .zero)
            #expect(rejected.isStable)
            for _ in 0..<120 {
                clock.time += 1.0 / 120
                tracker.poll()
                #expect(length(try #require(tracker.pose()).position) < 1e-9)
            }
            setPosition(-2.33, -5.36, -6.76)
            clock.time += 1.0 / 120
            tracker.poll()
            #expect(abs(try #require(tracker.pose()).position.x - 0.01) < 1e-5)
            let reset = DispatchSemaphore(value: 0)
            tracker.resetOrigin(centerYaw: 0, calibration: .init()) { yaw in
                #expect(yaw != nil)
                reset.signal()
            }
            #expect(reset.wait(timeout: .now() + 2) == .success)
            #expect(abs(sdk.symbol("test_reset_position_x", as: (@convention(c) () -> Float).self)() + 2.33) < 1e-5)
        }

        @Test func vitureTurnReturnRejectsGradualPositionRunawayAndResumesLeaning() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesExtrapolation = false
            let position = sdk.symbol("test_pose_position", as: (@convention(c) (Float, Float, Float) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let drift = SIMD3<Double>(-0.51, 0.16, 0.44)
            var peak = 0.0
            var returnError = 0.0
            for step in -120...360 {
                let t = Double(step) / 120
                let yaw = max(0, 1 - abs(2 * t - 1))
                let offset = SIMD3(-sin(yaw), 0, 1 - cos(yaw)) * 0.08
                let raw = offset + drift * max(0, min(1, (t - 0.5) / 1.3))
                clock.time += 1.0 / 120
                rotation(Float(cos(yaw / 2)), Float(sin(yaw / 2)))
                position(Float(raw.x), Float(raw.y), Float(raw.z))
                emit(t > 0 && t <= 1 ? (t <= 0.5 ? 2 : -2) : 0, clock.time)
                tracker.poll()
                let pose = try #require(tracker.pose())
                peak = max(peak, length(pose.position))
                if step == 60 { #expect(abs(pose.orientation.yawPitch.yaw - 1) < 1e-5) }
                if step >= 120 { returnError = max(returnError, length(pose.position)) }
            }
            #expect(peak > 0.06 && peak < 0.12)
            #expect(returnError < 0.005)
            for step in 1...60 {
                clock.time += 1.0 / 120
                position(Float(drift.x + Double(step) * 0.002), Float(drift.y), Float(drift.z))
                tracker.poll()
            }
            #expect(length(try #require(tracker.pose()).position - SIMD3(0.12, 0, 0)) < 1e-5)
        }

        @Test func manualCalibrationUsesGravityAtRestAndPreservesTheGyroFrame() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            let emit = sdk.symbol("test_emit_tilt_imu", as: (@convention(c) (Float, Float, Float, Double) -> Void).self)
            rotation(Float(cos(0.37)), Float(sin(0.37)))
            let tilt = -1.5 * Double.pi / 180
            for _ in 0..<480 {
                clock.time += 1.0 / 120
                emit(Float(-9.81 * sin(tilt)), Float(9.81 * cos(tilt)), 0, clock.time)
                tracker.poll()
            }
            let still = try #require(tracker.poseSample(extrapolate: false))
            #expect(abs(still.pose.orientation.sideTilt - tilt) < 0.001)
            #expect(abs(still.pose.orientation.yawPitch.yaw - 0.74) < 1e-6)
            for _ in 0..<120 {
                clock.time += 1.0 / 120
                emit(-0.5, 9.81, 2, clock.time)
                tracker.poll()
            }
            let turning = try #require(tracker.poseSample(extrapolate: false))
            #expect(abs(turning.pose.orientation.sideTilt - tilt) < 0.001)
            let gyro = try #require(turning.angularVelocity)
            #expect(length(turning.pose.orientation.act(gyro) - SIMD3(0, 2, 0)) < 1e-6)
        }

        @Test func independentViturePoseReadsFreshCacheWithoutRenderingScene() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = false
            tracker.poll()
            let source = ReprojectionPoseSource.viture(tracker, clock: { clock.time })
            let first = try #require(source.sample(clock.time))
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(1)
            for _ in 0..<24 {
                clock.time += 1.0 / 120
                sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
                tracker.poll()
            }
            let latest = try #require(source.sample(clock.time + 10))
            #expect(latest.orientation.yawPitch.yaw - first.orientation.yawPitch.yaw > 0.15)
            #expect(latest.horizon <= 0.05)
        }

        @Test func adaptiveVSyncRejectsStaleVitureTrackingEvenWhenCachedPoseRemainsStable() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.poll()
            let source = ReprojectionPoseSource.viture(tracker, clock: { clock.time })
            #expect(try #require(source.sample(clock.time)).isStable)
            clock.time += 0.2
            #expect(try #require(source.sample(clock.time)).isStable == false)
            tracker.poll()
            #expect(try #require(source.sample(clock.time)).isStable)
            clock.time -= 0.1
            #expect(try #require(source.sample(clock.time)).isStable == false)
        }

        @Test func firstPoseHasAWaitingDeadline() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            clock.time += 12
            #expect((tracker.poseAge ?? 0) >= 12)
        }

        @Test func independentViturePredictionStartsFromCurrentSDKPose() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            tracker.poll()
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
            let current = try #require(tracker.pose(predictTime: 0))
            let source = ReprojectionPoseSource.viture(tracker, clock: { clock.time })
            let sample = try #require(source.sample(clock.time + 0.02))
            let error = 2 * acos(min(1, abs(simd_dot(current.orientation.vector, sample.orientation.vector))))
            #expect(error < 1e-8)
            #expect(abs(sample.horizon - 0.02) < 1e-10)
        }

        @Test func connectionIsCheckedEvenWithoutAPose() throws {
            let sdk = try TestVitureSDK()
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(1)
            let tracker = try start(sdk, TrackerClock(), connected: { false })
            defer { stop(tracker) }
            tracker.poll()
            #expect(!tracker.isConnected)
        }

        @Test func missingPoseStillIntegratesFreshGyro() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = false
            tracker.poll()
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(1)
            for _ in 0..<12 {
                clock.time += 1.0 / 120
                sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
                tracker.poll()
            }
            let pose = try #require(tracker.pose())
            #expect(pose.orientation.yawPitch.yaw > 0.08)
            #expect(!pose.isStable)
            #expect((tracker.poseAge ?? 0) > 0.09)
        }

        @Test func predictionIncludesAgeOfCachedPose() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            tracker.poll()
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
            clock.time += 0.01
            let pose = try #require(tracker.pose(predictTime: 0.01))
            #expect(abs(pose.orientation.yawPitch.yaw - 0.02) < 0.001)
        }

        @Test func reportedHorizonMatchesThePredictedPoseIncludingItsAge() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            tracker.poll()
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
            clock.time += 0.01
            let sample = try #require(tracker.poseSample(predictTime: 0.02))
            #expect(abs(sample.predictionHorizon - 0.03) < 1e-6)
            #expect(abs(sample.pose.orientation.yawPitch.yaw - sample.predictionHorizon) < 1e-6)
        }

        @Test func reportedHorizonRespectsCapAndDisabledOrStalePrediction() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            tracker.poll()
            #expect(tracker.poseSample(predictTime: 0.2)?.predictionHorizon == 0)
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
            #expect(tracker.poseSample(predictTime: 0.2)?.predictionHorizon == 0.05)
            #expect(tracker.poseSample(predictTime: 0)?.predictionHorizon == 0)
            tracker.usesExtrapolation = false
            #expect(tracker.poseSample(predictTime: 0.2)?.predictionHorizon == 0)
            tracker.usesExtrapolation = true
            clock.time += 0.2
            #expect(tracker.poseSample(predictTime: 0.2)?.predictionHorizon == 0)
        }

        @Test func fusionDoesNotOverrideAStableSDKPose() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = false
            tracker.poll()
            for _ in 0..<120 {
                clock.time += 1.0 / 120
                sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(0.02, clock.time)
                tracker.poll()
            }
            let pose = try #require(tracker.pose())
            #expect(abs(pose.orientation.yawPitch.yaw) < 1e-6)
            #expect(pose.isStable)
        }

        @Test func predictionCannotExtendFusionPastTrackingLossWindow() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = true
            tracker.poll()
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(1)
            for step in 1...120 {
                clock.time += 1.0 / 120
                sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
                tracker.poll()
                if step == 29 {
                    let predicted = try #require(tracker.poseSample(predictTime: 0.05))
                    #expect(abs(predicted.pose.orientation.yawPitch.yaw - 0.25) < 1e-6)
                    #expect(abs(predicted.predictionHorizon - 1.0 / 120) < 1e-6)
                }
            }
            let frozen = try #require(tracker.poseSample(predictTime: 0.05))
            #expect(abs(frozen.pose.orientation.yawPitch.yaw - 0.25) < 1e-6)
            #expect(!frozen.pose.isStable)
            #expect(frozen.predictionHorizon == 0)
            #expect(clock.time - frozen.sampleTime > 0.7)
            #expect(!tracker.hasUsableOrientation)
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(0)
            clock.time += 1.0 / 120
            tracker.poll()
            let recovered = try #require(tracker.pose())
            #expect(abs(recovered.orientation.yawPitch.yaw - frozen.pose.orientation.yawPitch.yaw) < 0.02)
            #expect(recovered.isStable)
            for _ in 0..<240 {
                clock.time += 1.0 / 120
                tracker.poll()
            }
            #expect(abs(try #require(tracker.pose()).orientation.yawPitch.yaw) < 1e-5)
        }

        @Test func oldIMUDoesNotPredictMotion() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = false
            tracker.usesExtrapolation = true
            tracker.poll()
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, clock.time)
            clock.time += 0.5
            tracker.poll()
            let pose = try #require(tracker.pose(predictTime: 0.02))
            #expect(abs(pose.orientation.yawPitch.yaw) < 0.001)
        }
        @Test func tintIsRestoredOnDisableAndShutdown() throws {
            let sdk = try TestVitureSDK()
            let tracker = try start(sdk, TrackerClock())
            let film = sdk.symbol("test_film", as: (@convention(c) () -> Float).self)
            let writes = sdk.symbol("test_film_writes", as: (@convention(c) () -> Int32).self)
            tracker.setLensTint(false)
            tracker.poll()
            #expect(film() == 0)
            tracker.setLensTint(false)
            tracker.poll()
            #expect(writes() == 1)
            tracker.setLensTint(true)
            tracker.poll()
            #expect(film() == 1)
            tracker.setLensTint(nil)
            tracker.poll()
            #expect(film() == 0.75)
            tracker.setLensTint(false)
            tracker.poll()
            stop(tracker)
            #expect(film() == 0.75)
            #expect(sdk.trace == 123456)
        }

        @Test func unsupportedFilmControlDoesNotStopTracking() throws {
            let sdk = try TestVitureSDK()
            let tracker = try start(sdk, TrackerClock())
            defer { stop(tracker) }
            sdk.fail(at: 5)
            tracker.setLensTint(false)
            tracker.poll()
            #expect(!tracker.supportsFilmControl)
            #expect(tracker.pose() != nil)
        }

        @Test func initialAndRunningPoseTimeoutsAreDifferent() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            clock.time += 5
            #expect(!tracker.shouldRestart)
            clock.time += 6
            #expect(tracker.shouldRestart)
            tracker.poll()
            #expect(!tracker.shouldRestart)
            clock.time += 2.1
            #expect(tracker.shouldRestart)
        }

        @Test func callbackRegistrationFailureCleansUpDevice() throws {
            let sdk = try TestVitureSDK()
            sdk.fail(at: 4)
            #expect(throws: VitureTracker.StartError.self) { try start(sdk, TrackerClock()) }
            #expect(sdk.trace == 12456)
        }

        @Test(arguments: [Int32(2), 3])
        func startupFailurePreservesSDKCode(stage: Int32) throws {
            let sdk = try TestVitureSDK()
            sdk.fail(at: stage)
            do {
                let tracker = try start(sdk, TrackerClock())
                stop(tracker)
                Issue.record("SDK запустился после отказа")
            } catch VitureTracker.StartError.startupFailed(let operation, let code) {
                #expect(operation == (stage == 2 ? "initialize" : "start"))
                #expect(code == (stage == 2 ? -23 : 47))
            }
            #expect(sdk.trace == (stage == 2 ? 12456 : 123456))
        }

        @Test func startupTurnsReachRendererBeforeStablePositionWithFusion() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = true
            let mode = sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            mode(2)
            sdk.symbol("test_pose_position", as: (@convention(c) (Float, Float, Float) -> Void).self)(2, 3, 4)
            for degrees in [0.0, 3.5, 48.0, 40.4, 0.3] {
                let yaw = degrees * .pi / 180
                rotation(Float(cos(yaw / 2)), Float(sin(yaw / 2)))
                clock.time += 1.0 / 120
                emit(1, clock.time)
                tracker.poll()
                let sample = try #require(tracker.poseSample(predictTime: 0.03))
                #expect(abs(sample.pose.orientation.yawPitch.yaw - yaw) < 1e-6)
                #expect(sample.pose.position == .zero)
                #expect(!sample.pose.isStable)
                #expect(!tracker.hasUsablePose)
                #expect(sample.predictionHorizon == 0)
            }
            mode(1)
            clock.time += 1.0 / 120
            tracker.poll()
            #expect(abs(try #require(tracker.pose()).orientation.yawPitch.yaw - 0.3 * .pi / 180) < 1e-6)
            mode(0)
            rotation(1, 0)
            clock.time += 1.0 / 120
            emit(0, clock.time)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            #expect(abs(try #require(tracker.pose()).orientation.yawPitch.yaw) < 1e-6)
        }

        @Test func callbackDetectsFrozenPoseAndRecoversWithStableTracking() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            let tracker = try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104,
                                                  productName: "test", automaticallyPoll: false, clock: { clock.time },
                                                  connectionCheck: { true }, poseMode: .callback, nativeToHost: { $0 })
            defer { stop(tracker) }
            let status = sdk.symbol("test_native_status", as: (@convention(c) (Int32) -> Void).self)
            let pose = sdk.symbol("test_emit_pose", as: (@convention(c) (Double) -> Void).self)
            let imu = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            status(4)
            for _ in 0..<90 {
                clock.time += 1.0 / 120
                imu(1, clock.time)
                pose(clock.time)
                tracker.poll()
            }
            #expect(!tracker.hasUsablePose)
            #expect(tracker.shouldRestart)
            status(2)
            clock.time += 1.0 / 120
            pose(clock.time)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            #expect(!tracker.shouldRestart)
        }

        @Test func frozenUnstablePoseTriggersRestartDuringMotion() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.poll()
            let mode = sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)
            mode(2)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            for index in 0..<120 {
                clock.time += 1.0 / 120
                let sign: Float = index.isMultiple(of: 2) ? 1 : -1
                rotation(sign, sign * Float(index % 3) * 0.0001)
                emit(1, clock.time)
                tracker.poll()
            }
            #expect(tracker.shouldRestart)
            #expect(tracker.predictionFailureCount == 0)
            mode(1)
            tracker.poll()
            #expect(tracker.shouldRestart)
            mode(0)
            tracker.poll()
            #expect(!tracker.shouldRestart)
        }

        @Test(arguments: [120, 1000])
        func frozenStartupWithShortTurnsRecoversAfterWarmup(rate: Int) throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            let tracker = try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104,
                                                  productName: "test", automaticallyPoll: false, clock: { clock.time },
                                                  connectionCheck: { true }, poseMode: .callback, nativeToHost: { $0 })
            defer { stop(tracker) }
            let status = sdk.symbol("test_native_status", as: (@convention(c) (Int32) -> Void).self)
            let pose = sdk.symbol("test_emit_pose", as: (@convention(c) (Double) -> Void).self)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            status(4)
            for index in 0..<(31 * rate) {
                clock.time += 1.0 / Double(rate)
                emit(index % rate < rate / 10 ? 1 : 0.02, clock.time)
                pose(clock.time)
                tracker.poll()
                if index == 26 * rate { #expect(!tracker.shouldRestart) }
            }
            #expect(tracker.shouldRestart)
            status(2)
            clock.time += 1.0 / Double(rate)
            pose(clock.time)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            #expect(!tracker.shouldRestart)
        }

        @Test(arguments: [false, true])
        func prolongedUnstablePoseWithNoMismatchDoesNotRestart(poseMoves: Bool) throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(2)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            for index in 0..<(35 * 120) {
                clock.time += 1.0 / 120
                if poseMoves, index.isMultiple(of: 10 * 120) {
                    let angle = Float(index) / 12000
                    rotation(cos(angle), sin(angle))
                }
                emit(poseMoves && index % 120 < 24 ? 1 : 0.02, clock.time)
                tracker.poll()
                #expect(!tracker.shouldRestart)
            }
        }

        @Test(arguments: [false, true])
        func unstablePoseDoesNotTriggerRestartWithoutSustainedMismatch(poseMoves: Bool) throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)(2)
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            for index in 0..<360 {
                clock.time += 1.0 / 120
                if poseMoves {
                    let halfAngle = Float(index) / 240
                    rotation(cos(halfAngle), sin(halfAngle))
                }
                emit(poseMoves || index % 60 < 12 ? 1 : 0.02, clock.time)
                tracker.poll()
                #expect(!tracker.shouldRestart)
            }
        }

        @Test func outOfOrderIMUDoesNotReplaceLatestSample() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            let emit = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            emit(0, clock.time)
            clock.time += 0.2
            emit(1, clock.time - 1)
            #expect(tracker.latestIMU?.angularVelocity == .zero)
        }

        @Test func usablePoseRequiresFreshStableOrientation() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            let mode = sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            #expect(!tracker.hasUsablePose)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            clock.time += 0.16
            #expect(!tracker.hasUsablePose)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            rotation(0, 0)
            tracker.poll()
            #expect(!tracker.hasUsablePose)
            rotation(1, 0)
            mode(2)
            tracker.poll()
            #expect(!tracker.hasUsablePose)
            mode(0)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            mode(1)
            tracker.poll()
            #expect(!tracker.hasUsablePose)
        }

        @Test func disconnectedTrackerDoesNotAcceptFurtherPoses() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock, connected: { clock.time < 102 })
            defer { stop(tracker) }
            tracker.poll()
            #expect(tracker.hasUsablePose)
            clock.time += 2.1
            tracker.poll()
            #expect(!tracker.isConnected)
            #expect(!tracker.hasUsablePose)
            clock.time += 0.01
            tracker.poll()
            #expect((tracker.poseAge ?? 0) > 2)
        }

        @Test func stoppedTrackerIsReleased() throws {
            let sdk = try TestVitureSDK()
            weak var released: VitureTracker?
            do {
                let tracker = try start(sdk, TrackerClock())
                released = tracker
                stop(tracker)
                tracker.poll()
            }
            #expect(released == nil)
        }

        @Test func stoppingWaitsForSDKCallWithoutBlockingCaller() throws {
            let sdk = try TestVitureSDK()
            let tracker = try start(sdk, TrackerClock())
            tracker.poll()
            let shared = SharedTracker(tracker)
            sdk.symbol("test_block_next_pose", as: (@convention(c) () -> Void).self)()
            DispatchQueue.global().async { shared.value.poll() }
            let entered = sdk.symbol("test_wait_for_pose", as: (@convention(c) () -> Int32).self)()
            #expect(entered == 0)
            let done = DispatchSemaphore(value: 0)
            tracker.stop { done.signal() }
            #expect(done.wait(timeout: .now()) == .timedOut)
            #expect(tracker.pose() == nil)
            #expect(!tracker.hasUsablePose)
            sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)(1, 100)
            #expect(tracker.latestIMU == nil)
            sdk.symbol("test_release_pose", as: (@convention(c) () -> Void).self)()
            #expect(done.wait(timeout: .now() + 2) == .success)
            #expect(!tracker.hasUsablePose)
            #expect(sdk.symbol("test_overlapping_control", as: (@convention(c) () -> Int32).self)() == 0)
            #expect(sdk.trace == 123456)
        }

        @Test func resetRejectsOldCoordinateFrameUntilFreshCallback() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let device = try #require(sdk.library.createDevice(productID: 0x1104))
            let tracker = try VitureTracker.start(library: sdk.library, device: device, productID: 0x1104,
                                                  productName: "test", automaticallyPoll: false, clock: { clock.time },
                                                  connectionCheck: { true }, poseMode: .callback, nativeToHost: { $0 })
            defer { stop(tracker) }
            let emit = sdk.symbol("test_emit_pose", as: (@convention(c) (Double) -> Void).self)
            let angle = sdk.symbol("test_native_angle", as: (@convention(c) (Float) -> Void).self)
            let position = sdk.symbol("test_pose_position", as: (@convention(c) (Float, Float, Float) -> Void).self)
            angle(0.75)
            position(0.15, 0, 0)
            emit(clock.time)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            let done = DispatchSemaphore(value: 0)
            tracker.resetOrigin(centerYaw: 0, calibration: .init()) { yaw in
                #expect(yaw != nil)
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 2) == .success)
            #expect(!tracker.hasUsablePose)
            #expect(tracker.poseSample() == nil)
            #expect(!tracker.hasUsableOrientation)
            #expect(!tracker.shouldRestart)
            #expect(abs(sdk.symbol("test_reset_position_x", as: (@convention(c) () -> Float).self)() - 0.15) < 1e-5)
            clock.time += 0.01
            angle(0)
            position(0, 0, 0)
            emit(clock.time)
            tracker.poll()
            #expect(tracker.hasUsablePose)
            #expect(abs(try #require(tracker.pose()).orientation.yawPitch.yaw) < 1e-6)
        }

        @Test func stableFlagDoesNotConcealFrozenRotationDuringMotion() throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            let imu = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            for _ in 0..<90 {
                clock.time += 1.0 / 120
                imu(1, clock.time)
                tracker.poll()
            }
            #expect(tracker.shouldRestart)
            sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)(cos(0.1), sin(0.1))
            clock.time += 1.0 / 120
            tracker.poll()
            #expect(!tracker.shouldRestart)
        }

        @Test(arguments: [false, true])
        func rotationSurvivesPositionLossInBothModes(sixDof: Bool) throws {
            let sdk = try TestVitureSDK()
            let clock = TrackerClock()
            let tracker = try start(sdk, clock)
            defer { stop(tracker) }
            tracker.usesFusion = true
            tracker.usesExtrapolation = false
            var scene = VitureScenePosition()
            let mode = sdk.symbol("test_pose_mode", as: (@convention(c) (Int32) -> Void).self)
            let imu = sdk.symbol("test_emit_imu", as: (@convention(c) (Float, Double) -> Void).self)
            let rotation = sdk.symbol("test_pose_rotation", as: (@convention(c) (Float, Float) -> Void).self)
            let position = sdk.symbol("test_pose_position", as: (@convention(c) (Float, Float, Float) -> Void).self)
            var maxError = 0.0
            var shown = SIMD3<Double>.zero
            for step in -120...120 {
                let time = Double(max(0, step)) / 120
                clock.time += 1.0 / 120
                mode(step <= 0 ? 0 : 2)
                imu(step <= 0 ? 0 : 1, clock.time)
                position(step <= 0 ? Float(120 + step) / 1200 : 4, 0, 0)
                rotation(Float(cos(time / 2)), Float(sin(time / 2)))
                tracker.poll()
                let sample = try #require(tracker.poseSample())
                shown = scene.update(sample.pose.position, sampleTime: sample.positionTime, horizon: 0, enabled: sixDof)
                maxError = max(maxError, abs(sample.pose.orientation.yawPitch.yaw - time))
            }
            #expect(maxError < 0.001)
            #expect(abs(shown.x - (sixDof ? 0.1 : 0)) < 0.001)
            #expect(!tracker.diagnostics.positionReady)
            #expect(tracker.hasUsableOrientation)
            #expect(!tracker.shouldRestart)
        }

        @Test func concurrentPoseReadsResetsAndSettingsStayConsistent() throws {
            let sdk = try TestVitureSDK()
            let tracker = try start(sdk, TrackerClock())
            defer { stop(tracker) }
            tracker.poll()
            let shared = SharedTracker(tracker)
            let group = DispatchGroup()
            for worker in 0..<3 {
                DispatchQueue.global().async(group: group) {
                    for index in 0..<200 {
                        switch worker {
                        case 0:
                            shared.value.poll()
                        case 1:
                            shared.value.usesFusion = index.isMultiple(of: 2)
                            _ = shared.value.pose(predictTime: 0.01)
                            _ = shared.value.gyroBias
                        default:
                            if shared.value.pose() != nil { shared.value.resetOrigin(centerYaw: 0, calibration: .init()) }
                        }
                    }
                }
            }
            #expect(group.wait(timeout: .now() + 5) == .success)
            tracker.poll()
            let pose = try #require(tracker.pose())
            #expect(pose.orientation.vector.x.isFinite)
            #expect(abs(simd_length(pose.orientation.vector) - 1) < 1e-6)
        }

    }
}
