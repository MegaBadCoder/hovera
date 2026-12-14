import Foundation
import simd

struct VitureScenePosition {
    private var origin: SIMD3<Double>?
    private var lastSample: (raw: SIMD3<Double>, filtered: SIMD3<Double>, time: Double)?
    private var velocity = SIMD3<Double>.zero
    private var previousRate = SIMD3<Double>.zero
    private var displayed = SIMD3<Double>.zero
    private(set) var enabled = false

    mutating func update(_ position: SIMD3<Double>, sampleTime: Double?, horizon: Double, enabled: Bool) -> SIMD3<Double> {
        guard enabled else {
            if self.enabled { self = Self() }
            return .zero
        }
        self.enabled = true
        guard let sampleTime, sampleTime.isFinite, length_squared(position).isFinite else {
            lastSample = nil
            velocity = .zero
            previousRate = .zero
            return displayed
        }
        if origin == nil { origin = position }
        var filtered = position
        if let previous = lastSample {
            let dt = sampleTime - previous.time
            guard dt > 0 else { return displayed }
            if dt < 0.05 {
                let delta = position - previous.filtered
                let noise = max(0, 1 - length(delta) / 0.002)
                if noise > 0, dot(velocity, delta) < 0.10 * length(delta) {
                    filtered -= delta * exp(-dt / (0.035 * noise))
                }
                let rate = (position - previous.raw) / dt
                if length(rate) > 1.5 || dot(previousRate, rate) <= 0 {
                    velocity = .zero
                } else {
                    velocity += (rate - velocity) * (1 - exp(-dt / 0.015))
                }
                previousRate = rate
            } else {
                velocity = .zero
                previousRate = .zero
            }
        }
        lastSample = (position, filtered, sampleTime)
        let confidence = min(1, max(0, (length(velocity) - 0.025) / 0.05))
        let lead = confidence * min(0.025, max(0, horizon))
        displayed = filtered - (origin ?? filtered) + velocity * lead
        return displayed
    }
}
