import Foundation
import Testing
import simd
import RayDeskCore
@testable import RayDesk

@Suite struct ManualCalibrationTests {
    let adjustment = ViewCalibration(yaw: -.pi / 180, pitch: 11 * .pi / 180, roll: 0.01)

    @Test func genuineHeadTiltAndUnreliableAccelerationLeaveTheCorrectionAlone() {
        var horizon = VitureHorizon()
        let head = yawPitchQuat(yaw: 0.75, pitch: -0.18) * simd_quatd(angle: 0.22, axis: SIMD3(0, 0, 1))
        let gravity = head.inverse.act(SIMD3(0, 9.81, 0))
        for i in 0...360 {
            horizon.observe(head: head, acceleration: gravity, speed: 0, at: Double(i) / 120)
        }
        for i in 361...720 {
            horizon.observe(head: head, acceleration: gravity * 1.2 + SIMD3(0.3, 0, 0), speed: 0, at: Double(i) / 120)
        }
        #expect(abs(horizon.correction) < 1e-9)
    }

    @Test func theHorizonFollowsRotationAndIgnoresTranslation() {
        let raw = yawPitchQuat(yaw: 0.01, pitch: -0.22)
        let head = adjustment.apply(to: raw)
        let before = SceneView(head: head, offset: SIMD3(-0.0300, -0.0538, 0.0429))
        let after = SceneView(head: head, offset: SIMD3(-0.0460, -0.0425, 0.0406))
        let turned = SceneView(head: adjustment.apply(to: yawPitchQuat(yaw: 0.7, pitch: -0.22)), offset: .zero)
        let point = SIMD4<Float>(0, 0, -3, 1)
        #expect(length(before.horizon * point - after.horizon * point) < 1e-6)
        #expect(length(before.horizon * point - turned.horizon * point) > 1)
        #expect(length(before.panels * point - after.panels * point) > 0.01)
    }

    @Test func greenLineKeepsItsSlopeOnBothSidesAndOnReturn() {
        let projection = simd_float4x4.perspective(fovY: 0.5166, aspect: 1.6, near: 0.05, far: 100)
        func slope(_ yaw: Double, offset: SIMD3<Double>) -> Double {
            let raw = yawPitchQuat(yaw: yaw, pitch: -11 * .pi / 180)
            let view = SceneView(head: adjustment.apply(to: raw), offset: offset)
            func pixel(_ angle: Double) -> SIMD2<Float> {
                let point = SIMD4<Float>(Float(-3 * sin(angle)), 0, Float(-3 * cos(angle)), 1)
                let clip = projection * view.horizon * point
                return SIMD2(clip.x * 960, clip.y * 600) / clip.w
            }
            let delta = pixel(yaw - 0.32) - pixel(yaw + 0.32)
            return atan2(Double(delta.y), Double(delta.x))
        }
        for yaw in [0.0, -0.8, 0.75, 0] {
            let offset = SIMD3(-0.03 - 0.08 * sin(yaw), -0.054, 0.042 + 0.08 * (1 - cos(yaw)))
            #expect(abs(slope(yaw, offset: offset) + adjustment.roll) < 1e-5)
        }
    }
}
