import Testing
import simd
import RayDeskCore
@testable import RayDesk

private func readyPositionGuard() -> ViturePositionGuard {
    var guardrail = ViturePositionGuard()
    for step in 0...120 {
        _ = guardrail.update(.zero, stable: true, at: Double(step) / 120)
    }
    return guardrail
}

@Test(arguments: [120.0, 1000.0])
func positionGuardFollowsOrdinaryTurnAndLeanAfterSettling(rate: Double) {
    var guardrail = readyPositionGuard()
    let reference = yawPitchQuat(yaw: -0.3, pitch: -0.25)
    let origin = SIMD3<Double>(0.05, 0.03, 0.01)
    var largestError = 0.0
    for step in 1...Int(3 * rate) {
        let t = Double(step) / rate
        let yaw = -0.3 - min(1, max(0, 2 * (t - 0.5)))
        let head = yawPitchQuat(yaw: yaw, pitch: -0.25)
        let shift = min(1, 2 * t) * origin + SIMD3(0, 0, -0.25 * max(0, t - 2.1))
        let position = shift + eyeArcOffset(head: head, reference: reference)
        let result = guardrail.update(position, stable: true, at: 1 + t, head: head,
                                      angularSpeed: t > 0.5 && t <= 1 ? 2 : 0)
        largestError = max(largestError, length(result - position))
    }
    #expect(largestError < 1e-6)
    #expect(!guardrail.isHolding)
}

@Test func positionGuardDiscardsTurnAnchorAfterTrackingLoss() {
    var guardrail = readyPositionGuard()
    let initial = yawPitchQuat(yaw: 0, pitch: 0)
    let turned = yawPitchQuat(yaw: 0.9, pitch: 0)
    _ = guardrail.update(.zero, stable: true, at: 1.01, head: initial)
    let held = guardrail.update(SIMD3(0.7, 0.2, 0), stable: true, at: 1.05, head: turned, angularSpeed: 2)
    #expect(guardrail.isHolding)
    #expect(guardrail.update(nil, stable: false, at: 1.06) == held)
    for step in 1...120 {
        let result = guardrail.update(SIMD3(1, 1, 0), stable: true, at: 1.06 + Double(step) / 120, head: initial)
        #expect(length(result - held) < 1e-9)
    }
    #expect(!guardrail.isHolding)
}

@Test(arguments: [120.0, 1000.0])
func sixDofLeanSurvivesRepeatedTurnsWithoutStopping(rate: Double) {
    var guardrail = readyPositionGuard()
    let reference = yawPitchQuat(yaw: 0, pitch: 0)
    var largestError = 0.0
    var held = 0
    for index in 1...Int(4 * rate) {
        let t = Double(index) / rate
        let head = yawPitchQuat(yaw: 0.72 * sin(3 * t), pitch: -0.1 * sin(t))
        let lean = SIMD3(0.12 * sin(2 * t), 0.04 * sin(t), 0.21 * sin(1.25 * t))
        let raw = lean + eyeArcOffset(head: head, reference: reference)
        let shown = guardrail.update(raw, stable: true, at: t + 1, head: head, angularSpeed: abs(2.16 * cos(3 * t)))
        largestError = max(largestError, length(raw - shown))
        if guardrail.isHolding { held += 1 }
    }
    #expect(held == 0)
    #expect(largestError < 0.001)
}

@Test func sixDofLeanResumesDuringTheTurnAfterATeleport() {
    var guardrail = readyPositionGuard()
    let initial = yawPitchQuat(yaw: 0, pitch: 0)
    _ = guardrail.update(.zero, stable: true, at: 1.01, head: initial)
    var last = SIMD3<Double>.zero
    for index in 1...120 {
        let t = Double(index) / 120
        let head = yawPitchQuat(yaw: t, pitch: 0)
        let arc = eyeArcOffset(head: head, reference: initial)
        let raw = arc + SIMD3(0.7, 0, 0.20 * max(0, t - 0.3))
        last = guardrail.update(raw, stable: true, at: t + 1.01, head: head, angularSpeed: 1) - arc
    }
    #expect(!guardrail.isHolding)
    #expect(abs(last.x) < 0.005)
    #expect(abs(last.z - 0.14) < 0.005)
}

@Test func positionGuardRejectsStableSDKRunawayAndRecoversWithoutJump() {
    var guardrail = readyPositionGuard()
    var held = SIMD3<Double>.zero
    for step in 1...240 {
        let time = 1 + Double(step) / 120
        held = guardrail.update(SIMD3(0, -1.5, -1.7) * (time - 1), stable: true, at: time)
        #expect(length(held) < 0.5)
    }
    #expect(guardrail.isHolding)
    let recovery = SIMD3<Double>(-2.34, -5.36, -6.76)
    for step in 1...120 {
        let output = guardrail.update(recovery, stable: true, at: 3 + Double(step) / 120)
        #expect(length(output - held) < 1e-9)
    }
    #expect(!guardrail.isHolding)
    let moved = guardrail.update(recovery + SIMD3(0.01, 0, 0), stable: true, at: 4.01)
    #expect(length(moved - held - SIMD3(0.01, 0, 0)) < 1e-9)
}

@Test func positionGuardPreservesOrdinaryLeaningAndFreezesMissingOrUnstableSamples() {
    var guardrail = readyPositionGuard()
    for step in 1...120 {
        let position = SIMD3<Double>(0.3 * Double(step) / 120, 0, 0)
        #expect(length(guardrail.update(position, stable: true, at: 1 + Double(step) / 120) - position) < 1e-9)
    }
    let held = SIMD3<Double>(0.3, 0, 0)
    #expect(guardrail.update(SIMD3(10, 10, 10), stable: false, at: 2.01) == held)
    #expect(guardrail.update(nil, stable: false, at: 2.02) == held)
    #expect(guardrail.isHolding)
}

@Test func positionGuardRejectsNonfiniteValuesAndLongGapTeleports() {
    var guardrail = readyPositionGuard()
    #expect(guardrail.update(SIMD3(.nan, 0, 0), stable: true, at: 1.01) == .zero)
    #expect(guardrail.update(SIMD3(3, 0, 0), stable: true, at: 20) == .zero)
    #expect(guardrail.isHolding)
    for step in 1...60 {
        #expect(guardrail.update(SIMD3(3, 0, 0), stable: step % 10 != 0, at: 20 + Double(step) / 120) == .zero)
    }
    #expect(guardrail.isHolding)
}

@Test func positionGuardContainsRecordedDarkRoomRunaway() {
    let positions: [SIMD3<Double>] = [
        SIMD3(0.12, 0.02, -0.01), SIMD3(0.12, -0.02, -0.04),
        SIMD3(0.51, 0.17, -0.17), SIMD3(1.18, 0.80, -0.49),
        SIMD3(1.76, 1.65, -0.85), SIMD3(1.79, 2.13, -0.96),
        SIMD3(1.10, 1.69, -0.51), SIMD3(1.07, 1.50, -0.48),
        SIMD3(0.73, 0.86, -1.22), SIMD3(0.16, -0.22, -2.48)
    ]
    var guardrail = ViturePositionGuard()
    for step in 0...120 {
        _ = guardrail.update(positions[0], stable: true, at: Double(step) / 120)
    }
    for segment in 0..<(positions.count - 1) {
        for step in 1...120 {
            let fraction = Double(step) / 120
            let interpolated = positions[segment] * (1 - fraction) + positions[segment + 1] * fraction
            let output = guardrail.update(interpolated, stable: true, at: 1 + Double(segment) + fraction)
            #expect(length(output) < 1)
        }
    }
    #expect(guardrail.isHolding)
}
