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

@Test(arguments: [120, 1000])
func positionGuardKeepsTheOriginThroughTurnAndLeanCycles(rate: Int) {
    func ramp(_ t: Double) -> Double { min(1, max(0, t)) }
    let reference = yawPitchQuat(yaw: 0, pitch: 0)
    for (turn, lean, delay) in [(true, true, 0.0), (false, true, 0.0), (true, false, 0.0), (true, true, 0.55)] {
        var filter = readyPositionGuard()
        var previousYaw = 0.0
        var maxError = 0.0
        var last = SIMD3<Double>.zero
        for step in 1...(3 * rate) {
            let t = Double(step) / Double(rate)
            let returning = ramp((t - 1.25) / 0.8)
            let curve = 0.5 * (cos(.pi * returning) - cos(.pi * ramp(t / 0.5)))
            let yaw = turn ? 0.64 * curve : 0
            let head = yawPitchQuat(yaw: yaw, pitch: 0)
            let distance = delay == 0 ? 0.20 * curve : 0.208 * (ramp((t - delay) / 0.32) - returning)
            let raw = eyeArcOffset(head: head, reference: reference) + SIMD3(lean ? distance : 0, 0, 0)
            last = filter.update(raw, stable: true, at: 1 + t, head: head,
                                 angularSpeed: abs(yaw - previousYaw) * Double(rate))
            maxError = max(maxError, length(raw - last))
            previousYaw = yaw
        }
        #expect(maxError < 0.001)
        #expect(length(last) < 0.001)
    }
}

@Test(arguments: [120, 1000])
func positionGuardKeepsTranslationOnStartupAndAfterOneBadSample(rate: Int) {
    let origin = SIMD3<Double>(1.0, -0.5, 0.8)
    for startup in [false, true] {
        var filter = ViturePositionGuard()
        for step in -rate...(3 * rate) {
            let t = Double(step) / Double(rate)
            let shift = 0.15 * (min(1, max(0, t / 0.5)) - min(1, max(0, (t - 1.5) / 0.5)))
            let raw = origin + SIMD3(shift, 0, 0)
            let shown = filter.update(raw, stable: startup ? step >= 0 : step != 0, at: t + 1)
            if step == rate / 2 || step == rate || step == 3 * rate {
                #expect(abs(shown.x - shift) < 0.001)
                #expect(!filter.isHolding)
            }
        }
    }
}

@Test(arguments: [120, 1000])
func positionGuardRejectsIsolatedTeleportWithoutRebasingTheNextLean(rate: Int) {
    var filter = readyPositionGuard()
    let outlier = filter.update(SIMD3(1, 2, 3), stable: true, at: 1 + 1 / Double(rate))
    #expect(outlier == .zero)
    for step in 2...rate {
        let t = Double(step) / Double(rate)
        let raw = SIMD3<Double>(0, 0, -0.30 * min(1, t / 0.2))
        let shown = filter.update(raw, stable: true, at: 1 + t)
        if step == rate / 5 || step == rate { #expect(length(raw - shown) < 0.001) }
    }
}

@Test(arguments: [120, 1000])
func positionGuardConfirmsPersistentCoordinateStepWithoutMovingTheScene(rate: Int) {
    var filter = readyPositionGuard()
    let jump = SIMD3<Double>(0, 0, 0.2)
    var largestError = 0.0
    for step in 1...rate {
        let shown = filter.update(jump, stable: true, at: 1 + Double(step) / Double(rate))
        largestError = max(largestError, length(shown))
    }
    #expect(largestError < 0.001)
    #expect(!filter.isHolding)
    let moved = filter.update(jump + SIMD3(0.01, 0, 0), stable: true, at: 2.01)
    #expect(length(moved - SIMD3(0.01, 0, 0)) < 0.001)
}

@Test(arguments: [120, 1000])
func positionGuardIgnoresFastRotationAboutTheSensor(rate: Int) {
    var filter = readyPositionGuard()
    var previousYaw = 0.0
    var maxError = 0.0
    for step in 1...(2 * rate) {
        let t = Double(step) / Double(rate)
        let outward = 0.5 - 0.5 * cos(.pi * min(1, t / 0.18))
        let yaw = (.pi / 3) * (outward - min(1, max(0, (t - 0.8) / 0.6)))
        let head = yawPitchQuat(yaw: yaw, pitch: 0)
        let shown = filter.update(.zero, stable: true, at: 1 + t, head: head,
                                  angularSpeed: abs(yaw - previousYaw) * Double(rate))
        maxError = max(maxError, length(shown))
        previousYaw = yaw
    }
    #expect(maxError < 0.001)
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
