import Foundation
import simd

struct VitureScenePosition {
    private var origin: SIMD3<Double>?
    private var lastSample: (position: SIMD3<Double>, time: Double)?
    private var velocity = SIMD3<Double>.zero
    private(set) var enabled = false

    mutating func update(_ position: SIMD3<Double>, sampleTime: Double?, horizon: Double, enabled: Bool) -> SIMD3<Double> {
        guard enabled else {
            if self.enabled { self = Self() }
            return .zero
        }
        self.enabled = true
        guard let sampleTime else {
            lastSample = nil
            velocity = .zero
            return origin.map { position - $0 } ?? .zero
        }
        if origin == nil { origin = position }
        if let previous = lastSample {
            let dt = sampleTime - previous.time
            if dt > 0, dt < 0.05 {
                let rate = (position - previous.position) / dt
                if length(rate) > 1.5 || dot(velocity, rate) <= 0 {
                    velocity = .zero
                }
                if length(rate) <= 1.5 {
                    velocity += (rate - velocity) * (1 - exp(-dt / 0.015))
                }
            } else if dt != 0 {
                velocity = .zero
            }
        }
        lastSample = (position, sampleTime)
        let lead = length(velocity) > 0.04 ? min(0.025, max(0, horizon)) : 0
        return position - (origin ?? position) + velocity * lead
    }
}
