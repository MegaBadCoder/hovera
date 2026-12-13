import simd
import Testing
@testable import RayDeskCore

@Suite struct TrustedAngularVelocityTests {
    @Test func firstFreshSampleUsesTrustedWorldRateWithoutEMA() {
        var predictor = WorldLockPrediction()
        let head = simd_quatd(angle: 0.4, axis: normalize(SIMD3<Double>(1, 2, 3)))
        let rate = SIMD3<Double>(0.03, -0.04, 0.02)
        let output = predictor.predict(head, at: 1.001, sampleTime: 1, horizon: 0.025,
                                       worldAngularVelocity: rate)
        let expected = simd_quatd(angle: length(rate) * 0.025, axis: normalize(rate)) * head
        #expect(error(output, expected) < 1e-12)
        #expect(predictor.predictionAngularVelocity == rate)
    }

    @Test func tinyRealMotionRemainsPredictableBelowTheDerivativeThreshold() {
        var predictor = WorldLockPrediction()
        let rate = SIMD3<Double>(0, 0.0006, 0)
        for step in 0..<120 {
            let time = 1 + Double(step) / 120
            let head = simd_quatd(angle: rate.y * (time - 1), axis: SIMD3(0, 1, 0))
            let output = predictor.predict(head, at: time, sampleTime: time, horizon: 0.025,
                                           worldAngularVelocity: rate)
            let expected = simd_quatd(angle: rate.y * (time + 0.025 - 1), axis: SIMD3(0, 1, 0))
            #expect(error(output, expected) < 1e-12)
            #expect(predictor.predictionAngularVelocity == rate)
        }
    }

    @Test func trustedRateKeepsTheBasePoseUnchangedAtZeroHorizon() {
        var predictor = WorldLockPrediction()
        let head = simd_quatd(angle: 0.2, axis: SIMD3(1, 0, 0))
        let output = predictor.predict(head, at: 1, sampleTime: 1, horizon: 0,
                                       worldAngularVelocity: SIMD3(0, 1, 0))
        #expect(output.vector == head.vector)
        #expect(predictor.predictionAngularVelocity == SIMD3(0, 1, 0))
    }

    @Test func repeatedPoseSamplesUseEachTrustedRateWithoutEMA() {
        var predictor = WorldLockPrediction()
        let head = simd_quatd(angle: 0.2, axis: SIMD3(1, 0, 0))
        _ = predictor.predict(head, at: 1, sampleTime: 1, horizon: 0.025,
                              worldAngularVelocity: SIMD3(0.1, 0, 0))
        let rate = SIMD3<Double>(0, 0.2, 0)
        let output = predictor.predict(head, at: 1.008, sampleTime: 1, horizon: 0.033,
                                       worldAngularVelocity: rate)
        let expected = simd_quatd(angle: rate.y * 0.033, axis: SIMD3(0, 1, 0)) * head
        #expect(error(output, expected) < 1e-12)
        #expect(predictor.predictionAngularVelocity == rate)
    }

    @Test func futureSourceTimeStillRejectsTrustedPrediction() {
        var predictor = WorldLockPrediction()
        let head = simd_quatd(angle: 0.2, axis: SIMD3(1, 0, 0))
        let output = predictor.predict(head, at: 1, sampleTime: 1.01, horizon: 0.025,
                                       worldAngularVelocity: SIMD3(0, 1, 0))
        #expect(output.vector == head.vector)
        #expect(predictor.predictionAngularVelocity == .zero)
    }

    @Test func trustedSamplesLeaveCoherentHistoryForDerivativeFallback() {
        var predictor = WorldLockPrediction()
        _ = predictor.predict(simd_quatd(angle: 0, axis: SIMD3(0, 1, 0)), at: 1,
                              sampleTime: 1, horizon: 0.02, worldAngularVelocity: SIMD3(0, 0.7, 0))
        let head = simd_quatd(angle: 0.01, axis: SIMD3(0, 1, 0))
        let output = predictor.predict(head, at: 1.01, sampleTime: 1.01, horizon: 0.02, smoothing: false)
        #expect(error(output, simd_quatd(angle: 0.03, axis: SIMD3(0, 1, 0))) < 1e-12)
        #expect(length(predictor.predictionAngularVelocity - SIMD3(0, 1, 0)) < 1e-12)
    }

    @Test(arguments: [Double.nan, Double.infinity])
    func invalidTrustedRateUsesTheExistingDerivativeEstimator(invalid: Double) {
        var predictor = WorldLockPrediction()
        let bad = SIMD3<Double>(invalid, 0, 0)
        _ = predictor.predict(simd_quatd(angle: 0, axis: SIMD3(0, 1, 0)), at: 1,
                              sampleTime: 1, horizon: 0.02, smoothing: false, worldAngularVelocity: bad)
        let output = predictor.predict(simd_quatd(angle: 0.01, axis: SIMD3(0, 1, 0)), at: 1.01,
                                       sampleTime: 1.01, horizon: 0.02, smoothing: false, worldAngularVelocity: bad)
        #expect(error(output, simd_quatd(angle: 0.03, axis: SIMD3(0, 1, 0))) < 1e-12)
        #expect(length(predictor.predictionAngularVelocity - SIMD3(0, 1, 0)) < 1e-12)
    }

    @Test func staleSamplesAndReadGapsStillResetTrustedPrediction() {
        var predictor = WorldLockPrediction()
        let rate = SIMD3<Double>(0, 1, 0)
        let head = simd_quatd(angle: 0.01, axis: SIMD3(0, 1, 0))
        _ = predictor.predict(head, at: 1, sampleTime: 1, horizon: 0.025, worldAngularVelocity: rate)
        let stale = predictor.predict(head, at: 1.11, sampleTime: 1, horizon: 0.025, worldAngularVelocity: rate)
        #expect(stale.vector == head.vector)
        #expect(predictor.predictionAngularVelocity == .zero)
        let gap = predictor.predict(head, at: 1.31, sampleTime: 1.31, horizon: 0.025, worldAngularVelocity: rate)
        #expect(gap.vector == head.vector)
        #expect(predictor.predictionAngularVelocity == .zero)
        let resumed = predictor.predict(head, at: 1.32, sampleTime: 1.32, horizon: 0.025, worldAngularVelocity: rate)
        #expect(error(resumed, simd_quatd(angle: 0.035, axis: SIMD3(0, 1, 0))) < 1e-12)
    }

    @Test func calibratedWorldRateMatchesTheDerivativeOfTheCalibratedPose() {
        let calibration = ViewCalibration(yaw: 0.7, pitch: 0.3, roll: -0.2)
        let head = simd_quatd(angle: 0.6, axis: normalize(SIMD3<Double>(1, 2, -1)))
        let bodyRate = SIMD3<Double>(0.2, -0.3, 0.4)
        let dt = 1e-5
        let laterHead = head * simd_quatd(angle: length(bodyRate) * dt, axis: normalize(bodyRate))
        let delta = calibration.apply(to: laterHead) * calibration.apply(to: head).inverse
        let finiteDifference = rotationVector(delta) / dt
        let worldRate = calibration.apply(toAngularVelocity: bodyRate, head: head)
        #expect(length(worldRate - finiteDifference) < 1e-9)
        let yawOnly = ViewCalibration(yaw: calibration.yaw)
        #expect(length(worldRate - yawOnly.apply(toAngularVelocity: bodyRate, head: head)) < 1e-12)
        #expect(length(worldRate - calibration.apply(to: head).act(bodyRate)) > 0.01)
    }

    private func error(_ first: simd_quatd, _ second: simd_quatd) -> Double {
        length(rotationVector(first * second.inverse))
    }

    private func rotationVector(_ quaternion: simd_quatd) -> SIMD3<Double> {
        let q = quaternion.real < 0 ? simd_quatd(vector: -quaternion.vector) : quaternion
        let magnitude = length(q.imag)
        guard magnitude > 1e-14 else { return .zero }
        return q.imag * (2 * atan2(magnitude, q.real) / magnitude)
    }
}
