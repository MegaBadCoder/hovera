import Testing
@testable import RayDesk
import RayDeskCore

@Test func sessionRequiresMatchingTrackerAndPresentation() {
    for family in [GlassesDisplayFamily.rayNeo, .viture] {
        let external = family == .viture
        func state(_ display: GlassesDisplayFamily?, _ ray: Bool, _ sdk: Bool, _ source: Bool, _ age: Double, _ live: Int) -> SessionReadiness {
            SessionReadiness(display: display, rayNeo: ray, viture: sdk, external: source,
                             presentationAge: age, expected: 2, live: live)
        }
        #expect(state(nil, true, true, external, 0, 2) == .waiting)
        #expect(state(family, external, !external, external, 0, 2) == .tracking)
        #expect(state(family, !external, external, !external, 0, 2) == .presenting)
        #expect(state(family, !external, external, external, 2, 2) == .presenting)
        #expect(state(family, !external, external, external, 0, 1) == .capturing)
        #expect(state(family, !external, external, external, 0, 2) == .ready(family))
    }
}

@Test func sessionCannotEditUnallocatedPanels() {
    #expect(!SessionReadiness.waiting.canEdit(expected: 2, allocated: 0))
    #expect(!SessionReadiness.ready(.rayNeo).canEdit(expected: 2, allocated: 1))
    #expect(SessionReadiness.ready(.viture).canEdit(expected: 2, allocated: 2))
}

@Test func lostDisplayRequiresContinuousAbsenceAndOnlyRayNeoCanYieldAPanel() {
    var monitor = PanelRecovery()
    #expect(monitor.update(visible: false, rayNeo: true, count: 3, at: 0) == .keep)
    #expect(monitor.update(visible: true, rayNeo: true, count: 3, at: 1) == .keep)
    #expect(monitor.update(visible: false, rayNeo: true, count: 3, at: 2) == .keep)
    #expect(monitor.update(visible: false, rayNeo: true, count: 3, at: 4) == .yieldLast)
    #expect(monitor.update(visible: false, rayNeo: true, count: 2, at: 7) == .keep)
    #expect(monitor.update(visible: false, rayNeo: false, count: 2, at: 8) == .suspend)
    #expect(monitor.update(visible: false, rayNeo: false, count: 0, at: 9) == .keep)
    #expect(monitor.update(visible: true, rayNeo: false, count: 0, at: 10) == .restore)
}

@Test func aPanelWithoutFirstFrameCanBeRemovedOnlyWithMatchingSlots() {
    #expect(SessionReadiness.capturing.canRemove(expected: 3, allocated: 3))
    #expect(!SessionReadiness.capturing.canRemove(expected: 3, allocated: 0))
    #expect(!SessionReadiness.capturing.canRemove(expected: 1, allocated: 1))
    #expect(!SessionReadiness.waiting.canRemove(expected: 3, allocated: 3))
}
