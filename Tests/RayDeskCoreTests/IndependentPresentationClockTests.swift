import Testing
import RayDeskCore
@testable import RayDesk

@Test func independentPresenterMeasuresLatencyWithAdaptiveVSyncDisabled() {
    let clock = AdaptivePresentationClock()
    let pacer = PresentationFramePacer(refreshPeriod: 1 / 120)
    let pacing = AsyncReprojection.observePresentation(clock: clock, pacer: pacer, now: 100, displayTarget: 100.025, presented: 100.033,
                                            synchronized: true, adaptiveVSync: false)
    #expect(pacing == nil)
    #expect(abs(clock.targetTime(now: 200, displayTarget: 200.025, synchronized: true) - 200.033) < 1e-9)
}

@Test func independentPresenterDoesNotMixSyncModeMeasurementsOrUnpresentedFrames() {
    let clock = AdaptivePresentationClock()
    let pacer = PresentationFramePacer(refreshPeriod: 1 / 120)
    _ = AsyncReprojection.observePresentation(clock: clock, pacer: pacer, now: 100, displayTarget: 100.025, presented: 100.033,
                                   synchronized: true, adaptiveVSync: false)
    _ = AsyncReprojection.observePresentation(clock: clock, pacer: pacer, now: 100, displayTarget: 100.025, presented: 100.016,
                                   synchronized: false, adaptiveVSync: false)
    _ = AsyncReprojection.observePresentation(clock: clock, pacer: pacer, now: 101, displayTarget: 101.025, presented: 0,
                                   synchronized: true, adaptiveVSync: false)
    #expect(abs(clock.targetTime(now: 200, displayTarget: 200.025, synchronized: true) - 200.033) < 1e-9)
    #expect(abs(clock.targetTime(now: 200, displayTarget: 200.025, synchronized: false) - 200.016) < 1e-9)
}
