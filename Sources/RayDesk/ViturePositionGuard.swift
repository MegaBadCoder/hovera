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
    private let correctionTimeConstant = 0.055
    private let recoverySeconds = 0.75
    private let maximumSampleGap = 0.25
    private let recoveryRadius = 0.03
    private let motionWindow = 0.10
    private let turnRecoverySeconds = 0.16
    private let maximumNeckSpeed = 0.48
    private let neckNoiseAllowance = 0.004
    private let historyInterval = 1.0 / 120
    private var history: [Sample] = []
    private var jump: SIMD3<Double>?
    private var candidate: Sample?
    private var previousTime: Double?
    private var offset = SIMD3<Double>.zero
    private var output = SIMD3<Double>.zero
    private var lastHead: simd_quatd?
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
        guard let last = history.last else {
            resume(position, at: time, head: head)
            return output
        }
        let elapsed = time - last.time
        guard elapsed > 0 else { return output }
        while history.count > 1, time - history[0].time > 1 { history.removeFirst() }
        let distance = length(position - last.position)
        if let jump, elapsed <= maximumSampleGap, distance < length(position - jump), distance <= motionAllowance(elapsed) {
            hold()
            self.jump = nil
        }
        if !isHolding, distance > motionAllowance(elapsed) { jump = position }
        if followTurn(position, head: head, speed: angularSpeed, at: time, dt: dt) { return output }
        if jump == nil, elapsed <= maximumSampleGap, history.allSatisfy({ sample in
            length(position - sample.position) <= motionAllowance(time - sample.time)
        }) {
            output = position + offset
            isHolding = false
            candidate = nil
            if history.count > 1, last.time - history[history.count - 2].time < historyInterval {
                history.removeLast()
            }
            history.append(sample(position, at: time, head: head))
            return output
        }
        if !isHolding { hold() }
        if let candidate, length(position - candidate.position) <= recoveryRadius {
            if time - candidate.time >= recoverySeconds {
                resume(position, at: time, head: head)
            }
        } else {
            candidate = Sample(time: time, position: position)
        }
        return output
    }

    private func motionAllowance(_ elapsed: Double) -> Double {
        min(0.04 + 2 * elapsed, 0.28 + 0.4 * elapsed)
    }

    private func turnAnchor(for position: SIMD3<Double>, neck: SIMD3<Double>, at time: Double) -> SIMD3<Double>? {
        guard let last = history.last, let lastNeck = last.neck else { return nil }
        if length(position - last.position) > motionAllowance(time - last.time) { return lastNeck }
        guard let reversal = history.last(where: { time - $0.time >= motionWindow }),
              let baseline = reversal.neck,
              length(neck - baseline) > neckNoiseAllowance + maximumNeckSpeed * (time - reversal.time),
              let before = history.last(where: { reversal.time - $0.time >= motionWindow }),
              let earlierNeck = before.neck, length(earlierNeck - baseline) < recoveryRadius else { return nil }
        let arc = reversal.position - baseline
        let inbound = arc - (before.position - earlierNeck)
        let outbound = (position - neck) - arc
        guard dot(inbound, outbound) < -neckNoiseAllowance * neckNoiseAllowance else { return nil }
        return baseline
    }

    private mutating func followTurn(_ position: SIMD3<Double>, head: simd_quatd?, speed: Double,
                                     at time: Double, dt: Double?) -> Bool {
        guard let head, abs(simd_length_squared(head.vector) - 1) < 0.001 else {
            recoveryNeck = nil
            lastHead = nil
            return false
        }
        defer { lastHead = head }
        guard let lastHead, let dt else { return false }
        let neck = position - head.act(eyesFromNeck)
        if !isHolding {
            guard speed >= turnStartSpeed,
                  let baseline = turnAnchor(for: position, neck: neck, at: time) else { return false }
            recoveryNeck = baseline + offset
            isHolding = true
            candidate = nil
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
        if history.isEmpty || jump != nil || length(position + offset - output) > motionAllowance(maximumSampleGap) {
            offset = output - position
        } else {
            output = position + offset
        }
        isHolding = false
        jump = nil
        lastHead = head
        recoveryNeck = nil
        history = [sample(position, at: time, head: head)]
        candidate = nil
    }

    private mutating func hold() {
        lastHead = nil
        recoveryNeck = nil
        isHolding = true
        candidate = nil
    }
}
