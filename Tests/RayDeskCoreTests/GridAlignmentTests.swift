import Testing
import simd
@testable import RayDeskCore

@Suite struct GridAlignmentTests {
    let origin = SIMD3<Double>(-0.03, -0.054, 0.042)
    let center = ScreenPose(yaw: -0.01172, pitch: 0.00699, distance: 1.2528, width: 1, aspect: 16.0 / 9,
                            tilt: -0.01794, roll: 0, pan: -0.01612)
    let forward = SIMD3<Double>(0, 0, -1)
    let threshold = 3 * Double.pi / 180

    @Test(arguments: ScreenJoin.allCases)
    func arrangementCentersSelectedPanelInTranslatedView(join: ScreenJoin) throws {
        var screens = SpatialScene.defaultLayout(count: 3, aspect: center.aspect)
        screens.swapAt(1, 2)
        screens[2] = center
        let scene = SpatialScene(screens: screens)
        scene.arrangeInArc(around: 2, join: join, margin: 0.04, gridOrigin: origin)
        let anchor = scene.screens[2]
        let hit = try #require(anchor.intersect(rayDirection: forward, rayOrigin: origin))
        #expect(length(hit.uv - SIMD2(0.5, 0.5)) < 1e-9)
        #expect(length(anchor.normal + forward) < 1e-9)
        #expect(abs(length(anchor.center - origin) - length(center.center - origin)) < 1e-9)
        let left = scene.screens[0].center - origin
        let right = scene.screens[1].center - origin
        #expect(length(left - right * SIMD3(-1, 1, 1)) < 1e-9)
        if join == .hinge {
            #expect(abs(length(edgeMidpoint(anchor, .left) - edgeMidpoint(scene.screens[0], .right)) - 0.04) < 1e-9)
        }
    }

    @Test func gridTakesPriorityOverAnOffCenterNeighbor() throws {
        let left = attached(center, to: center, on: .left, join: .hinge)
        let result = snapped(center, index: 0, among: [center, left], threshold: threshold, join: .hinge,
                             gridOrigin: origin)
        let hit = try #require(result.pose.intersect(rayDirection: forward, rayOrigin: origin))
        #expect(length(hit.uv - SIMD2(0.5, 0.5)) < 1e-9)
        #expect(result.neighbor == nil)
    }

    @Test func disabledOrOccupiedGridLeavesThePoseAlone() {
        #expect(snapped(center, index: 0, among: [center], threshold: threshold, join: .hinge,
                        enabled: false, gridOrigin: origin).pose == center)
        #expect(snapped(center, index: 0, among: [center, center], threshold: threshold,
                        join: .hinge, gridOrigin: origin).pose == center)
        let side = SpatialScene.defaultLayout(count: 3, aspect: 1.6)[0]
        let scene = SpatialScene(screens: [side, center])
        scene.arrangeInArc(around: 0, join: .hinge, gridOrigin: origin)
        #expect(scene.screens[0] == side)
    }

    @Test func gatherUsesCurrentViewpointAndClearsOldPanelRotations() throws {
        let scene = SpatialScene(screens: [center, center, center])
        let head = yawPitchQuat(yaw: 0.25, pitch: -0.15)
        scene.gatherInFront(head: head, origin: origin)
        let ray = head.act(forward)
        let hit = try #require(scene.screens[1].intersect(rayDirection: ray, rayOrigin: origin))
        #expect(length(hit.uv - SIMD2(0.5, 0.5)) < 1e-9)
        #expect(length(scene.screens[1].normal + ray) < 1e-9)
    }
}
