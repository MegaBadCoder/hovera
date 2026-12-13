import Foundation
import RayDeskCore
import Testing
import simd
@testable import RayDesk

@Suite struct VitureHorizonTests {
    private let gravity = SIMD3<Double>(0, 9.81, 0)
    private let degree = Double.pi / 180

    @Test(arguments: [120, 1000])
    func worldVerticalProjectsIntoEachViewDuringTurnAndReturn(rate: Int) {
        var horizon = VitureHorizon()
        let calibration = ViewCalibration(pitch: 11 * degree, roll: -0.5 * degree)
        let worldError = yawPitchQuat(yaw: 0, pitch: 2 * degree)
        let initial = yawPitchQuat(yaw: 0, pitch: -calibration.pitch)
        for i in 0...5 * rate {
            horizon.observe(head: worldError * initial, acceleration: initial.inverse.act(gravity),
                            speed: 0, at: Double(i) / Double(rate))
        }
        var time = 5.0
        for yaw in [0.0, 60, 0, -60, 0] {
            time += 1 / Double(rate)
            let actual = yawPitchQuat(yaw: yaw * degree, pitch: -calibration.pitch)
            let head = worldError * actual
            horizon.observe(head: head, acceleration: nil, speed: 2, at: time)
            let corrected = head * simd_quatd(angle: horizon.correction, axis: SIMD3(0, 0, 1))
            #expect(abs(calibration.apply(to: corrected).sideTilt - calibration.roll) < 0.05 * degree)
        }
    }

    @Test(arguments: [120, 1000])
    func lateralAccelerationWithoutRotationDoesNotBecomeTilt(rate: Int) {
        let head = yawPitchQuat(yaw: 0, pitch: -11 * degree)
        for warmup in [0, 3 * rate] {
            var horizon = VitureHorizon()
            var largestCorrection = 0.0
            for i in 0...warmup + 2 * rate {
                let moving = i >= warmup && i < warmup + 3 * rate / 5
                let acceleration = gravity + SIMD3(moving ? 0.45 : 0, 0, 0)
                horizon.observe(head: head, acceleration: head.inverse.act(acceleration),
                                speed: 0, at: Double(i) / Double(rate))
                largestCorrection = max(largestCorrection, abs(horizon.correction))
            }
            #expect(largestCorrection < 0.05 * degree)
        }
    }

    @Test func rotatingReferencePreservesGravityWhenRecenteringAndTurningBack() {
        var horizon = VitureHorizon()
        let worldError = yawPitchQuat(yaw: 0, pitch: 2 * degree)
        let head = yawPitchQuat(yaw: 60 * degree, pitch: -11 * degree)
        for i in 0...480 {
            horizon.observe(head: worldError * head, acceleration: head.inverse.act(gravity),
                            speed: 0, at: Double(i) / 120)
        }
        let prior = horizon.correction
        #expect(abs(prior) > degree)
        let yaw = -(worldError * head).yawPitch.yaw
        let newReference = yawPitchQuat(yaw: yaw, pitch: 0) * worldError
        horizon.learningPaused = true
        horizon.rotateReference(by: yaw)
        #expect(horizon.learningPaused)
        #expect(horizon.correction == prior)
        horizon.observe(head: newReference * head, acceleration: nil, speed: 0, at: 4.01)
        #expect(abs(horizon.correction - prior) < 1e-9)
        let front = yawPitchQuat(yaw: 0, pitch: -11 * degree)
        horizon.observe(head: newReference * front, acceleration: nil, speed: 2, at: 4.02)
        #expect(abs(horizon.correction) < 1e-9)
    }

    @Test func manualCalibrationPausesLearningAndRequiresFreshStillSamples() {
        var horizon = VitureHorizon()
        let head = yawPitchQuat(yaw: 0, pitch: 0)
        let tilted = simd_quatd(angle: 1.5 * degree, axis: SIMD3(0, 0, 1))
        for i in 0...480 {
            horizon.observe(head: head, acceleration: tilted.inverse.act(gravity), speed: 0, at: Double(i) / 120)
        }
        let prior = horizon.correction
        #expect(abs(prior - 1.5 * degree) < 0.05 * degree)
        for i in 481...1560 {
            horizon.learningPaused = i <= 960
            horizon.observe(head: head, acceleration: gravity, speed: 0, at: Double(i) / 120)
            if i == 960 || i == 1020 { #expect(abs(horizon.correction - prior) < 1e-9) }
        }
        #expect(abs(horizon.correction) < 0.05 * degree)
    }
}
