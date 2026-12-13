import Foundation
import simd

struct VitureHorizon {
    private static let vertical = SIMD3<Double>(0, 1, 0)
    private static let maximumTilt = 4 * Double.pi / 180
    private static let minimumAgreement = cos(0.75 * Double.pi / 180)

    private struct StillWindow {
        var sum = SIMD3<Double>.zero
        var duration = 0.0
        var candidate: SIMD3<Double>?
        var stableDuration = 0.0

        mutating func add(_ acceleration: SIMD3<Double>, dt: Double) -> SIMD3<Double>? {
            sum += acceleration * dt
            duration += dt
            if duration >= 0.08 {
                let up = normalize(sum)
                if let candidate, dot(candidate, up) >= minimumAgreement {
                    stableDuration += duration
                    self.candidate = normalize(candidate + (up - candidate) * (duration / stableDuration))
                } else {
                    candidate = up
                    stableDuration = duration
                }
                duration = 0
                sum = .zero
            }
            return stableDuration >= 0.75 ? candidate : nil
        }
    }

    var learningPaused = false
    private var previousTime: Double?
    private var window = StillWindow()
    private var worldUp = vertical
    private(set) var correction = 0.0

    mutating func rotateReference(by yaw: Double) {
        guard yaw.isFinite else { return }
        worldUp = simd_quatd(angle: yaw, axis: Self.vertical).act(worldUp)
        window = StillWindow()
        previousTime = nil
    }

    mutating func observe(head: simd_quatd, acceleration: SIMD3<Double>?, speed: Double, at time: Double) {
        let dt = previousTime.map { time - $0 } ?? 0
        previousTime = time
        guard abs(length_squared(head.vector) - 1) < 0.001 else {
            window = StillWindow()
            return
        }
        if !learningPaused, dt > 0, dt < 0.1, speed < 0.15, let acceleration,
           abs(length(acceleration) - 9.81) < 0.25 {
            let measured = head.act(normalize(acceleration))
            if let up = window.add(measured, dt: dt), up.y >= cos(Self.maximumTilt) {
                worldUp = normalize(worldUp + (up - worldUp) * (1 - exp(-dt / 0.75)))
            }
        } else {
            window = StillWindow()
        }
        let reference = head.inverse.act(Self.vertical)
        let gravity = head.inverse.act(worldUp)
        let delta = atan2(gravity.x * reference.y - gravity.y * reference.x,
                          gravity.x * reference.x + gravity.y * reference.y)
        let confidence = min(1, max(0, (hypot(reference.x, reference.y) - 0.2) / 0.4))
        correction = min(Self.maximumTilt, max(-Self.maximumTilt, delta)) * confidence
    }
}
