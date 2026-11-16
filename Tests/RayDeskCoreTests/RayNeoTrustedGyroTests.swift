import simd
import Testing
@testable import RayDeskCore
@testable import RayDesk

@Suite struct RayNeoTrustedGyroTests {
    @Test func freshReadySnapshotSuppliesCorrectedBodyRateWithoutPredictingTheBasePose() throws {
        let filter = readyFilter(rate: SIMD3(0.2, 0.7, -0.3))
        let raw = filter.prediction(at: 10.025, bias: 0, limit: 0.045, fallback: 0.018, extrapolate: false)
        let sample = try #require(source(filter).sample(10.025))
        let rate = try #require(sample.bodyAngularVelocity)
        #expect(sample.isStable)
        #expect(sample.sampleTime == raw.sampleTime)
        #expect(sample.horizon == raw.horizon)
        #expect(sample.orientation.vector == raw.orientation.vector)
        #expect(length(rate - raw.angularVelocity) < 1e-12)
        #expect(length(rate - (SIMD3(0.2, 0.7, -0.3) - filter.appliedGyroBias)) < 1e-12)
    }

    @Test func disabledProfileRetainsDerivativePrediction() throws {
        let filter = readyFilter(rate: SIMD3(0, 1, 0))
        let sample = try #require(source(filter, enabled: false).sample(10.025))
        #expect(sample.isStable)
        #expect(sample.bodyAngularVelocity == nil)
    }

    @Test func expiredAndUnreadySnapshotsDoNotSupplyTrustedRate() throws {
        let ready = readyFilter(rate: SIMD3(0, 1, 0))
        let expired = try #require(source(ready).sample(10.11))
        #expect(!expired.isStable)
        #expect(expired.bodyAngularVelocity == nil)
        let filter = OrientationFilter()
        filter.update(gyro: .zero, accel: SIMD3(0, 1, 0), magnetometer: nil, dt: 0.002, sampleTime: 10)
        let unready = try #require(source(filter).sample(10.025))
        #expect(!unready.isStable)
        #expect(unready.bodyAngularVelocity == nil)
    }

    @Test func firstPredictionUsesGyroInCalibratedWorldAxesAndSharesRateWithScanout() throws {
        let filter = readyFilter(rate: SIMD3(0.2, 0.7, -0.3))
        let sample = try #require(source(filter).sample(10.025))
        let calibration = ViewCalibration(yaw: 0.4, pitch: 0.28, roll: -0.15)
        let bodyRate = try #require(sample.bodyAngularVelocity)
        let worldRate = calibration.apply(toAngularVelocity: bodyRate, head: sample.orientation)
        var predictor = WorldLockPrediction()
        let output = predictor.predict(calibration.apply(to: sample.orientation), at: 10.001,
                                       sampleTime: sample.sampleTime, horizon: sample.horizon,
                                       worldAngularVelocity: worldRate)
        let expected = calibration.apply(to: advanced(sample.orientation, rate: bodyRate, time: sample.horizon))
        #expect(error(output, expected) < 1e-12)
        let scanout = ScanoutPrediction(reference: output, angularVelocity: predictor.predictionAngularVelocity,
                                       duration: 1 / 120, maximumAdditionalTime: 0.045 - sample.horizon,
                                       enabled: true, bottomToTop: false)
        let expectedBottom = calibration.apply(to: advanced(sample.orientation, rate: bodyRate, time: sample.horizon + 1 / 120))
        #expect(error(scanout.bottom, expectedBottom) < 1e-12)
    }

    @Test func tinyRotationIsPredictedOnFirstFrameBelowPoseDerivativeThreshold() throws {
        let filter = readyFilter(rate: SIMD3(0, 0.0006, 0))
        let sample = try #require(source(filter).sample(10.025))
        var predictor = WorldLockPrediction()
        let rate = try #require(sample.bodyAngularVelocity)
        let output = predictor.predict(sample.orientation, at: 10.001, sampleTime: sample.sampleTime,
                                       horizon: sample.horizon, worldAngularVelocity: sample.orientation.act(rate))
        #expect(error(output, advanced(sample.orientation, rate: rate, time: sample.horizon)) < 1e-12)
        #expect(error(output, sample.orientation) > 0.000001)
    }

    private func source(_ filter: OrientationFilter, enabled: Bool = true) -> ReprojectionPoseSource {
        .rayNeo(filter, bias: 0, limit: 0.045, fallback: 0.018, useIMUPrediction: enabled)
    }

    private func readyFilter(rate: SIMD3<Double>) -> OrientationFilter {
        let filter = OrientationFilter()
        filter.kp = 0
        filter.restoresFirmwareZero = false
        filter.update(gyro: .zero, accel: SIMD3(0, 1, 0), magnetometer: nil, dt: 0.002, sampleTime: 9.4)
        for index in 1...300 {
            filter.update(gyro: rate, accel: SIMD3(0, 1, 0), magnetometer: nil,
                          dt: 0.002, sampleTime: 9.4 + Double(index) * 0.002)
        }
        return filter
    }

    private func advanced(_ head: simd_quatd, rate: SIMD3<Double>, time: Double) -> simd_quatd {
        head * simd_quatd(angle: length(rate) * time, axis: normalize(rate))
    }

    private func error(_ lhs: simd_quatd, _ rhs: simd_quatd) -> Double {
        let delta = simd_normalize(lhs * rhs.inverse)
        return 2 * atan2(length(delta.imag), abs(delta.real))
    }
}
