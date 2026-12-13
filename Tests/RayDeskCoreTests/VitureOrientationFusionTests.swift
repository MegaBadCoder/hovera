import Foundation
import Testing
import simd
@testable import VitureSDK

private let yawAxis = SIMD3<Double>(0, 1, 0)

@Test func stablePoseDefinesTheOrientation() {
    var fusion = VitureOrientationFusion()
    let pose = simd_quatd(angle: 0.4, axis: yawAxis)
    var output: simd_quatd?
    for step in 0..<240 {
        output = fusion.update(pose: pose, stable: true, gyro: .zero, time: Double(step) / 120)
    }
    let angle = 2 * acos(min(1, abs((output ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)).vector.z)))
    #expect(angle >= 0)
    let difference = (output ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)) * pose.inverse
    #expect(abs(2 * acos(min(1, abs(difference.real)))) < 0.01)
}

@Test func unstablePoseDoesNotDragTheWorld() {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), stable: true, gyro: .zero, time: 0)
    let drifted = simd_quatd(angle: 0.8, axis: yawAxis)
    var output = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    for step in 1...120 {
        output = fusion.update(pose: drifted, stable: false, gyro: .zero, time: Double(step) / 120) ?? output
    }
    #expect(abs(2 * acos(min(1, abs(output.real)))) < 0.01)
}

@Test func gyroCarriesTheOrientationWhenPoseIsUnstable() {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), stable: true, gyro: .zero, time: 0)
    let rate = SIMD3<Double>(0, 1, 0)
    var output = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    for step in 1...12 {
        output = fusion.update(pose: nil, stable: false, gyro: rate, time: Double(step) / 120) ?? output
    }
    let yaw = output.yawPitch.yaw
    #expect(abs(yaw - 0.1) < 1e-6)
}

@Test func gyroBiasIsLearnedAtRest() {
    var fusion = VitureOrientationFusion()
    let bias: SIMD3<Double> = [0.01, 0, 0]
    for step in 0...2000 {
        _ = fusion.update(pose: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), stable: true, gyro: bias, time: Double(step) / 120)
    }
    #expect(abs(fusion.gyroBias.x - 0.01) < 0.002)
}


@Test func gyroBiasIsLearnedFromStillnessWithoutStableVIO() {
    var fusion = VitureOrientationFusion()
    let bias = SIMD3<Double>(0, 0.02, 0)
    for step in 0...3000 {
        _ = fusion.update(pose: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), stable: false, gyro: bias,
                          time: Double(step) / 200, still: true)
    }
    #expect(abs(fusion.gyroBias.y - 0.02) < 0.004)
}

@Test func stablePoseRemainsAuthoritativeWhileTheHeadIsMovingFast() {
    var fusion = VitureOrientationFusion()
    let start = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    _ = fusion.update(pose: start, stable: true, gyro: .zero, time: 0)
    let drifted = simd_quatd(angle: 0.3, axis: yawAxis)
    let rate = SIMD3<Double>(0, 2.0, 0)
    var output = start
    for step in 1...60 {
        output = fusion.update(pose: drifted, stable: true, gyro: rate, time: Double(step) / 120) ?? output
    }
    let yaw = output.yawPitch.yaw
    #expect(abs(yaw - 0.3) < 1e-6)
}

@Test func biasLearningDoesNotRequireAnOrientation() {
    var fusion = VitureOrientationFusion()
    for step in 0...2400 {
        _ = fusion.update(pose: nil, stable: false, gyro: SIMD3(0, 0.02, 0), time: Double(step) / 120, still: true)
    }
    #expect(abs(fusion.gyroBias.y - 0.02) < 0.001)
}

@Test func stationaryStablePoseDoesNotAccumulateGyroTilt() throws {
    var fusion = VitureOrientationFusion()
    let pose = simd_quatd(angle: 0.2, axis: yawAxis)
    var maximumError = 0.0
    for step in 0...600 {
        let result = fusion.update(pose: pose, stable: true, gyro: SIMD3(0.02, 0, 0.01),
                                   time: Double(step) / 120)
        let output = try #require(result)
        let difference = output * pose.inverse
        maximumError = max(maximumError, abs(2 * acos(min(1, abs(difference.real)))))
    }
    #expect(maximumError < 1e-6)
}

@Test func stablePoseImmediatelyCorrectsSmallGyroErrorAfterTrackingReturns() throws {
    var fusion = VitureOrientationFusion()
    let start = simd_quatd(angle: 0, axis: yawAxis)
    _ = fusion.update(pose: start, stable: true, gyro: .zero, time: 0)
    _ = fusion.update(pose: nil, stable: false, gyro: yawAxis, time: 0.1)
    let pose = simd_quatd(angle: 0.109, axis: yawAxis)
    let result = fusion.update(pose: pose, stable: true, gyro: yawAxis, time: 0.11)
    let output = try #require(result)
    let difference = output * pose.inverse
    #expect(abs(2 * acos(min(1, abs(difference.real)))) < 1e-6)
}

@Test func prolongedTrackingLossStopsGyroDrift() throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    var output: simd_quatd?
    for step in 1...600 {
        output = fusion.update(pose: nil, stable: false, gyro: SIMD3(0, 1, 0), time: Double(step) / 120)
    }
    let yaw = try #require(output).yawPitch.yaw
    #expect(abs(yaw - 0.25) < 1e-6)
}

@Test func unstablePoseDoesNotStartOrRenewGyroWindow() throws {
    var fusion = VitureOrientationFusion()
    let pose = simd_quatd(angle: 0, axis: yawAxis)
    _ = fusion.update(pose: pose, stable: false, gyro: SIMD3(0, 1, 0), time: 0)
    let initial = fusion.update(pose: pose, stable: false, gyro: SIMD3(0, 1, 0), time: 0.1)
    #expect(abs(try #require(initial).yawPitch.yaw) < 1e-6)
    #expect(fusion.remainingPredictionTime(at: 0.1) == 0)
    _ = fusion.update(pose: pose, stable: true, gyro: .zero, time: 1)
    var output: simd_quatd?
    for step in 1...120 {
        output = fusion.update(pose: pose, stable: false, gyro: SIMD3(0, 1, 0), time: 1 + Double(step) / 120)
    }
    #expect(abs(try #require(output).yawPitch.yaw - 0.25) < 1e-6)
    #expect(fusion.remainingPredictionTime(at: 2) == 0)
    fusion.reset()
    #expect(fusion.remainingPredictionTime(at: 2) == 0)
    let reset = fusion.update(pose: pose, stable: false, gyro: SIMD3(0, 1, 0), time: 2.1)
    #expect(abs(try #require(reset).yawPitch.yaw) < 1e-6)
}

@Test func delayedPollDoesNotApplyCurrentGyroToAnExpiredWindow() throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    let result = fusion.update(pose: nil, stable: false, gyro: SIMD3(0, 1, 0), time: 1)
    #expect(abs(try #require(result).yawPitch.yaw) < 1e-6)
}

@Test(arguments: [120, 1000], [false, true])
func relativeRotationSurvivesLongPositionLoss(rate: Int, hasIMU: Bool) throws {
    var fusion = VitureOrientationFusion()
    let start = simd_quatd(angle: 0.3, axis: SIMD3(1, 0, 0))
    _ = fusion.update(pose: start, stable: true, gyro: .zero, time: 0)
    var largestError = 0.0
    for i in 1...2 * rate {
        let t = Double(i) / Double(rate)
        let head = start * simd_quatd(angle: min(t, 2 - t), axis: yawAxis)
        let gyro = hasIMU ? (t <= 1 ? yawAxis : -yawAxis) : nil
        let sdk = i.isMultiple(of: 2) ? head : simd_quatd(vector: -head.vector)
        let sample = fusion.update(pose: sdk, stable: false, gyro: gyro, time: t)
        let shown = try #require(sample)
        largestError = max(largestError, 2 * acos(min(1, abs(simd_dot(shown.vector, head.vector)))))
    }
    #expect(largestError < 1e-6)
    #expect(fusion.remainingPredictionTime(at: 2) == 0)
}

@Test(arguments: [120, 1000])
func repeatedOrientationSamplesDoNotDoubleCountGyroMotion(rate: Int) throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    var error = 0.0
    for i in 1...rate {
        let t = Double(i) / Double(rate)
        let yaw = Double(i - i % 4) / Double(rate)
        let pose = simd_quatd(angle: yaw, axis: yawAxis)
        let sample = fusion.update(pose: pose, stable: false, gyro: yawAxis, time: t)
        let shown = try #require(sample)
        if i.isMultiple(of: 4) { error = max(error, abs(shown.yawPitch.yaw - t)) }
    }
    #expect(error < 1e-6)
}

@Test(arguments: [120, 1000])
func positionLossRejectsDriftAndRestartsFromCurrentHeading(rate: Int) throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    var maxError = 0.0
    for i in 1...2 * rate {
        let t = Double(i) / Double(rate)
        let expected = max(0, t - 1)
        let pose = simd_quatd(angle: min(1, t) * 0.2 + expected, axis: yawAxis)
        let sample = fusion.update(pose: pose, stable: false, gyro: t <= 1 ? .zero : yawAxis, time: t)
        let result = try #require(sample)
        maxError = max(maxError, abs(result.yawPitch.yaw - expected))
    }
    #expect(maxError < 1e-6)
}

@Test(arguments: [120, 1000], [-1.2, 1.2])
func recoveryLimitsRelocalizationWithoutSuppressingNewTurns(rate: Int, relocation: Double) throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    var previous = 0.0
    var maximumStep = 0.0
    var minimumStep = Double.infinity
    for i in 1...5 * rate {
        let t = Double(i) / Double(rate)
        let stable = i > rate
        let pose = simd_quatd(angle: min(t, 1.5) + (stable ? relocation : 0), axis: yawAxis)
        let gyro = t <= 1.5 ? yawAxis : .zero
        let sample = fusion.update(pose: pose, stable: stable, gyro: gyro, time: t)
        let shown = try #require(sample)
        let yaw = shown.yawPitch.yaw
        maximumStep = max(maximumStep, abs(yaw - previous))
        if t <= 1.5 { minimumStep = min(minimumStep, yaw - previous) }
        previous = yaw
    }
    #expect(minimumStep > 0.95 / Double(rate))
    #expect(maximumStep < 3 / Double(rate))
    #expect(abs(previous - (1.5 + relocation)) < 1e-6)
}

@Test(arguments: [120, 1000])
func intermittentPositionLockDoesNotMoveTheRotationAnchor(rate: Int) throws {
    var fusion = VitureOrientationFusion()
    var maximumError = 0.0
    for i in 0...2 * rate {
        let t = Double(i) / Double(rate)
        let stable = i.isMultiple(of: rate / 2)
        let expected = t * 0.9
        let pose = simd_quatd(angle: expected, axis: yawAxis)
        let sample = fusion.update(pose: pose, stable: stable, gyro: yawAxis * 0.9, time: t)
        let shown = try #require(sample)
        maximumError = max(maximumError, abs(shown.yawPitch.yaw - expected))
    }
    #expect(maximumError < 1e-6)
}

@Test func staleOrInvalidDataDoesNotRefreshFrozenOrientation() throws {
    var fusion = VitureOrientationFusion()
    let start = simd_quatd(angle: 0, axis: yawAxis)
    _ = fusion.update(pose: start, stable: true, gyro: .zero, time: 0)
    for i in 1...120 {
        _ = fusion.update(pose: start, stable: false, gyro: yawAxis, time: Double(i) / 120)
    }
    #expect(fusion.lastOrientationTime == 0.25)
    let invalid = simd_quatd(vector: SIMD4(.nan, 0, 0, 0))
    let held = fusion.update(pose: invalid, stable: true, gyro: SIMD3(.infinity, 0, 0), time: 1.1)
    #expect(abs(try #require(held).yawPitch.yaw - 0.25) < 1e-6)
    #expect(fusion.lastOrientationTime == 0.25)
    let moved = simd_quatd(angle: -2.3, axis: yawAxis)
    let recovery = fusion.update(pose: moved, stable: true, gyro: nil, time: 3)
    #expect(abs(try #require(recovery).yawPitch.yaw - 0.25) < 0.02)
    fusion.reset()
    #expect(fusion.lastOrientationTime == nil)
    let afterReset = fusion.update(pose: moved, stable: true, gyro: nil, time: 3.01)
    #expect(abs(try #require(afterReset).yawPitch.yaw + 2.3) < 1e-6)
}

@Test(arguments: [120, 1000])
func sdkJitterCannotMasqueradeAsAnIMUTurn(rate: Int) throws {
    var fusion = VitureOrientationFusion()
    _ = fusion.update(pose: simd_quatd(angle: 0, axis: yawAxis), stable: true, gyro: .zero, time: 0)
    var result: simd_quatd?
    for i in 1...rate {
        let jitter = simd_quatd(angle: 0.0002 * Double(i % 3), axis: yawAxis)
        result = fusion.update(pose: jitter, stable: false, gyro: yawAxis, time: Double(i) / Double(rate))
    }
    #expect(abs(try #require(result).yawPitch.yaw - 0.25) < 1e-6)
    #expect(fusion.lastOrientationTime == 0.25)
}
