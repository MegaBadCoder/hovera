import Foundation
import RayDeskCore
import simd

struct ViturePositionGuard {
    private struct Turn {
        let head: simd_quatd
        let origin: SIMD3<Double>
        var lastMotion: Double
    }

    private struct Sample {
        let time: Double
        let position: SIMD3<Double>
    }

    private let turnStartSpeed = 0.7
    private let turnEndSpeed = 0.25
    private let turnRecoveryWindow = 1.0
    private let correctionTimeConstant = 0.055
    private let recoverySeconds = 0.75
    private let maximumSampleGap = 0.25
    private let recoveryRadius = 0.03
    private var history: [Sample] = []
    private var candidate: Sample?
    private var previousTime: Double?
    private var offset = SIMD3<Double>.zero
    private var output = SIMD3<Double>.zero
    private var lastHead: simd_quatd?
    private var turn: Turn?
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
                history.append(Sample(time: time, position: position))
                return output
            }
            hold()
        }
        if let candidate, length(position - candidate.position) <= recoveryRadius {
            if time - candidate.time >= recoverySeconds {
                offset = output - position
                isHolding = false
                turn = nil
                history = [Sample(time: time, position: position)]
                self.candidate = nil
            }
        } else {
            candidate = Sample(time: time, position: position)
        }
        return output
    }

    private mutating func followTurn(_ position: SIMD3<Double>, head: simd_quatd?, speed: Double,
                                     at time: Double, dt: Double?) -> Bool {
        guard let head, abs(simd_length_squared(head.vector) - 1) < 0.001 else {
            turn = nil
            lastHead = nil
            return false
        }
        defer { lastHead = head }
        guard let lastHead, let dt else { return false }
        if !isHolding, turn == nil, speed >= turnStartSpeed {
            turn = Turn(head: lastHead, origin: output, lastMotion: time)
        }
        if speed >= turnEndSpeed { turn?.lastMotion = time }
        guard let anchor = turn else { return false }
        if !isHolding, time - anchor.lastMotion > turnRecoveryWindow {
            turn = nil
            return false
        }
        let target = anchor.origin + eyeArcOffset(head: head, reference: anchor.head)
        if !isHolding {
            guard length(position + offset - target) > recoveryRadius else { return false }
            beginRecovery()
        }
        let previous = anchor.origin + eyeArcOffset(head: lastHead, reference: anchor.head)
        output = target + (output - previous) * exp(-dt / correctionTimeConstant)
        guard speed >= turnEndSpeed else { return false }
        candidate = nil
        return true
    }

    private mutating func hold() {
        lastHead = nil
        turn = nil
        beginRecovery()
    }

    private mutating func beginRecovery() {
        isHolding = true
        candidate = nil
        history.removeAll(keepingCapacity: true)
    }
}
