import Foundation
import RayDeskCore
import simd

struct DisplayPrediction {
    private var predictor = WorldLockPrediction()
    private var shown: simd_quatd?
    private var readTime: Double?
    private var sourceTime: Double?
    private var lastRate: (value: SIMD3<Double>, time: Double)?
    private var recentSpeed = 0.0
    private var acceleration = SIMD3<Double>.zero
    private var correction: simd_quatd?
    private var holding = false
    private(set) var predictionAngularVelocity = SIMD3<Double>.zero

    mutating func predict(_ head: simd_quatd, at now: Double, sampleTime: Double?, horizon: Double,
                          smoothing: Bool, worldAngularVelocity rate: SIMD3<Double>?, viture: Bool = false,
                          angularVelocityTime: Double? = nil) -> simd_quatd {
        guard viture, let time = sampleTime else {
            let output = predictor.predict(head, at: now, sampleTime: sampleTime, horizon: horizon,
                                           smoothing: smoothing, worldAngularVelocity: rate)
            predictionAngularVelocity = predictor.predictionAngularVelocity
            return output
        }
        let dt = now - (readTime ?? now)
        readTime = now
        let age = now - time
        let repeated = sourceTime == time
        guard (-0.005..<0.1).contains(age), !(repeated && horizon == 0 && age > 0.01) else {
            holding = true
            lastRate = nil
            recentSpeed = 0
            acceleration = .zero
            predictionAngularVelocity = .zero
            return shown ?? head
        }
        if holding || dt >= 0.1 || dt < 0 {
            predictor = WorldLockPrediction()
            lastRate = nil
        }
        let velocity = turnRate(rate, at: angularVelocityTime ?? time, poseTime: time, horizon: horizon)
        var output = predictor.predict(head, at: now, sampleTime: time, horizon: horizon,
                                       smoothing: smoothing, worldAngularVelocity: velocity)
        predictionAngularVelocity = predictor.predictionAngularVelocity
        if let shown, let sourceTime, holding || time - sourceTime > 0.05 {
            let delta = simd_normalize(shown * output.inverse)
            let angle = 2 * atan2(length(delta.imag), abs(delta.real))
            let expected = length(predictionAngularVelocity) * min(1 / 60, max(0, dt))
            correction = angle > expected + 0.008 ? delta : nil
        }
        holding = false
        sourceTime = time
        if let correction {
            let angle = 2 * atan2(length(correction.imag), abs(correction.real))
            let step = min(1 / 60, max(0, dt))
            let fraction = min(1 - exp(-step / 0.06), 1.2 * step / max(angle, 1e-8))
            let remainder = simd_slerp(correction, simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), fraction)
            self.correction = angle > 1e-5 ? remainder : nil
            output = simd_normalize(remainder * output)
        }
        shown = output
        return output
    }

    private mutating func turnRate(_ rate: SIMD3<Double>?, at time: Double, poseTime: Double,
                                   horizon: Double) -> SIMD3<Double>? {
        guard let rate, length_squared(rate).isFinite, time.isFinite else {
            lastRate = nil
            recentSpeed = 0
            acceleration = .zero
            return nil
        }
        let dt = time - (lastRate?.time ?? time)
        guard let previous = lastRate, (0...0.05).contains(dt) else {
            lastRate = (rate, time)
            recentSpeed = length(rate)
            acceleration = .zero
            return rate
        }
        if dt >= 0.0005 {
            lastRate = (rate, time)
            recentSpeed = max(length(rate), recentSpeed * exp(-dt / 0.06))
            let measured = (rate - previous.value) / dt
            let bounded = measured * min(1, 20 / max(1, length(measured)))
            acceleration += (bounded - acceleration) * (1 - exp(-dt / 0.016))
        }
        let confidence = min(1, recentSpeed / 0.2)
        let midpoint = 0.5 * min(horizon, 0.035) + min(0.005, max(-0.005, poseTime - time))
        return rate + acceleration * (midpoint * confidence)
    }
}
