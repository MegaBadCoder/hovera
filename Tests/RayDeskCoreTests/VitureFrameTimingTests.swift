import Foundation
import Testing
import simd
import RayDeskCore
@testable import RayDesk

@Suite struct VitureFrameTimingTests {
    private let period = 1.0 / 120

    @Test(arguments: ["delivery", "lateCallback", "gap"])
    func turnDoesNotFollowRenderThreadJitter(scenario: String) {
        let amplitude = Double.pi / 9
        let frequency = 2 * Double.pi
        var prediction = DisplayPrediction()
        var previousError = 0.0
        var worstStep = 0.0
        for frame in 0...240 {
            if scenario == "gap" && (27...29).contains(frame % 60) { continue }
            let t = Double(frame) * period
            let age = scenario == "delivery" && frame.isMultiple(of: 3) ? 0.006 : 0.001
            let delay = scenario == "lateCallback" && frame.isMultiple(of: 3) ? 0.006 : 0
            let sample = t - age
            let rate = amplitude * frequency * cos(frequency * sample)
            let head = yawPitchQuat(yaw: amplitude * sin(frequency * sample), pitch: 0)
            let target = t + 3 * period
            let result = prediction.predict(head, at: t + delay, sampleTime: sample, horizon: target - sample,
                                            smoothing: false, worldAngularVelocity: SIMD3(0, rate, 0), viture: true)
            let error = result.yawPitch.yaw - amplitude * sin(frequency * target)
            if frame > 60 { worstStep = max(worstStep, abs(error - previousError)) }
            previousError = error
        }
        let degrees = worstStep * 180 / Double.pi
        #expect(degrees < 0.03)
    }

    @Test func sceneLeadDoesNotFollowASingleDelayedPresentation() throws {
        var state = AsyncReprojection.State()
        state.external = true
        state.sampleTime = 100
        state.poseTargetTime = 100 + 3 * period
        state.lastPresentedTime = 100 + 4 * period
        let now = state.lastPresentedTime + 0.001
        let target = try #require(state.sceneTarget(at: now, refreshPeriod: period, scanout: true))
        #expect(abs(target - now - 4.5 * period) < 1e-9)
    }
}

extension VitureFrameTimingTests {
    @Test(arguments: [true, false])
    func singleMissDoesNotShiftTheFollowingFrames(synchronized: Bool) {
        let clock = AdaptivePresentationClock(refreshPeriod: period)
        let targetLead = synchronized ? 2 * period : 0
        let lead = 3 * period
        for i in 0...90 {
            let now = 100 + Double(i) * period
            let target = now + targetLead
            let actual = now + lead + (i == 40 ? period : 0)
            clock.observe(now: now, displayTarget: target, presented: actual, synchronized: synchronized)
            if i == 43 {
                clock.observe(now: now - period, displayTarget: target - period, presented: now + lead, synchronized: synchronized)
                clock.observe(now: now, displayTarget: target, presented: 0, synchronized: synchronized)
            }
            if i > 3 {
                let next = clock.targetTime(now: now + period, displayTarget: target + period, synchronized: synchronized)
                #expect(abs(next - now - period - lead) < 1e-9)
            }
        }
    }

    @Test func persistentQueueChangeConvergesWithoutMixingModes() {
        let clock = AdaptivePresentationClock(refreshPeriod: period)
        var lead = 3 * period
        for i in 0...60 {
            let now = 100 + Double(i) * period
            let target = now + 2 * period
            clock.observe(now: now, displayTarget: target, presented: now + 2 * period, synchronized: false)
            let actual = now + (i < 10 ? 3 : 4) * period
            clock.observe(now: now, displayTarget: target, presented: actual, synchronized: true)
            let estimate = clock.targetTime(now: now, displayTarget: target, synchronized: true) - now
            if i > 3 {
                #expect(abs(estimate - lead) < 0.101 * period)
                #expect(abs(clock.targetTime(now: now, displayTarget: target, synchronized: false) - target) < 1e-9)
            }
            lead = estimate
        }
        #expect(abs(lead - 4 * period) < 1e-6)
    }

    @Test func cadenceSeparatesDroppedFramesFromPresentationGaps() {
        var cadence = PresentationCadence()
        cadence.observe(presented: 100, target: 100, period: period, angularSpeed: 0, submittedLate: false)
        cadence.observe(presented: 0, target: 100 + period, period: period, angularSpeed: 1, submittedLate: true)
        let before = cadence.takeInterval()
        #expect(before.turnDrops == 1 && before.turns == 1 && before.lateSubmissions == 1)
        #expect(before.presented == 1 && before.longGaps == 0)
        cadence.observe(presented: 100 + 2 * period, target: 100 + period, period: period, angularSpeed: 2, submittedLate: false)
        cadence.observe(presented: 100 + period, target: 100 + period, period: period, angularSpeed: 0, submittedLate: false)
        cadence.observe(presented: 100 + 3 * period, target: 100 + 3 * period, period: period, angularSpeed: 0, submittedLate: false)
        let after = cadence.takeInterval()
        #expect(after.turnDrops == 0 && after.turns == 1 && after.lateSubmissions == 0)
        #expect(after.turnLongGaps == 1 && after.longGaps == 1)
        #expect(abs(after.maximumTurnAngle - 2 * period) < 1e-9)
        #expect(abs(after.maximumGap - 2 * period) < 1e-9)
    }
}
