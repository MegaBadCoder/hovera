import Foundation
import RayDeskCore
import simd

struct ViturePositionGuard {
    private struct Sample {
        let time: Double
        let position: SIMD3<Double>
        var neck: SIMD3<Double>?
    }

    private let turnStartSpeed = 0.7
    private let turnEndSpeed = 0.25
    private let turnRecoveryWindow = 1.0
    private let correctionTimeConstant = 0.055
    private let recoverySeconds = 0.75
    private let maximumSampleGap = 0.25
    private let recoveryRadius = 0.03
    private let motionWindow = 0.10
    private let turnRecoverySeconds = 0.16
    private let maximumNeckSpeed = 0.48
    private let neckNoiseAllowance = 0.004
    private var history: [Sample] = []
    private var candidate: Sample?
    private var previousTime: Double?
    private var offset = SIMD3<Double>.zero
    private var output = SIMD3<Double>.zero
    private var lastHead: simd_quatd?
    private var lastTurnTime: Double?
    private var recoveryNeck: SIMD3<Double>?
    private(set) var isHolding = true

    mutating func update(_ position: SIMD3<Double>?, stable: Bool, at time: Double,
                         head: simd_quatd? = nil, angularSpeed: Double = 0) -> SIMD3<Double> {
        guard time.isFinite else { hold(); return output }
        let dt = previousTime.map { time - $0 }
        previousTime = time
        if let dt, dt <= 0 || dt > maximumSampleGap { hold() }
        guard stable, let position, position.x.isFinite, position.y.isFinite, position.z.isFinite else {
            hold()
            return output
        }
        if followTurn(position, head: head, speed: angularSpeed, at: time, dt: dt) { return output }
        if !isHolding {
            history.removeAll { time - $0.time > 1 }
            let plausible = history.allSatisfy { sample in
                let elapsed = time - sample.time
                let allowance = elapsed < 0.1 ? 0.04 + 2 * elapsed : 0.12 + 0.6 * elapsed
                return length(position - sample.position) <= allowance
            }
            if plausible {
                output = position + offset
                history.append(sample(position, at: time))
                return output
            }
            hold()
        }
        if let candidate, length(position - candidate.position) <= recoveryRadius {
            if time - candidate.time >= recoverySeconds {
                resume(position, at: time)
            }
        } else {
            candidate = Sample(time: time, position: position)
        }
        return output
    }

    private mutating func followTurn(_ position: SIMD3<Double>, head: simd_quatd?, speed: Double,
                                     at time: Double, dt: Double?) -> Bool {
        guard let head, abs(simd_length_squared(head.vector) - 1) < 0.001 else {
            lastTurnTime = nil
            recoveryNeck = nil
            lastHead = nil
            return false
        }
        defer { lastHead = head }
        guard let lastHead, let dt else { return false }
        if let lastTurnTime, !isHolding, time - lastTurnTime > turnRecoveryWindow {
            self.lastTurnTime = nil
        }
        if !isHolding, speed >= (lastTurnTime == nil ? turnStartSpeed : turnEndSpeed) {
            lastTurnTime = time
        }
        guard lastTurnTime != nil else { return false }
        let neck = position - head.act(eyesFromNeck)
        if !isHolding {
            guard let reference = history.last(where: { time - $0.time >= motionWindow && $0.neck != nil })
                    ?? history.first(where: { $0.neck != nil }),
                  let baseline = reference.neck else { return false }
            let limit = max(0.04, neckNoiseAllowance + maximumNeckSpeed * (time - reference.time))
            guard length(neck - baseline) > limit else { return false }
            recoveryNeck = baseline + offset
            beginRecovery()
        }
        guard let recoveryNeck else { return false }
        let target = recoveryNeck + head.act(eyesFromNeck)
        let previous = recoveryNeck + lastHead.act(eyesFromNeck)
        output = target + (output - previous) * exp(-dt / correctionTimeConstant)
        if let candidate, let baseline = candidate.neck,
           length(neck - baseline) <= neckNoiseAllowance + maximumNeckSpeed * (time - candidate.time) {
            if time - candidate.time >= turnRecoverySeconds {
                resume(position, at: time, head: head)
            }
        } else {
            candidate = Sample(time: time, position: position, neck: neck)
        }
        return true
    }

    private func sample(_ position: SIMD3<Double>, at time: Double, head: simd_quatd? = nil) -> Sample {
        Sample(time: time, position: position, neck: (head ?? lastHead).map { position - $0.act(eyesFromNeck) })
    }

    private mutating func resume(_ position: SIMD3<Double>, at time: Double, head: simd_quatd? = nil) {
        offset = output - position
        isHolding = false
        lastTurnTime = nil
        recoveryNeck = nil
        history = [sample(position, at: time, head: head)]
        candidate = nil
    }

    private mutating func hold() {
        lastHead = nil
        lastTurnTime = nil
        recoveryNeck = nil
        beginRecovery()
    }

    private mutating func beginRecovery() {
        isHolding = true
        candidate = nil
        history.removeAll(keepingCapacity: true)
    }
}
