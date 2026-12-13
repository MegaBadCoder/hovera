import Testing
import simd
import RayDeskCore
import VitureSDK
@testable import RayDesk

@Test func sixDofSwitchDoesNotReuseMotionFromThreeDof() {
    var scene = VitureScenePosition()
    let stored = SIMD3<Double>(0.15, 0, 0.26)
    let lean = SIMD3<Double>(0.10, 0, -0.05)
    let off = scene.update(stored, sampleTime: 1, horizon: 0.02, enabled: false)
    let lost = scene.update(stored, sampleTime: nil, horizon: 0.02, enabled: true)
    let start = scene.update(stored + lean, sampleTime: 2, horizon: 0.02, enabled: true)
    let moved = scene.update(stored, sampleTime: 2.5, horizon: 0.02, enabled: true)
    let held = scene.update(stored, sampleTime: nil, horizon: 0.02, enabled: true)
    let disabled = scene.update(stored, sampleTime: 3, horizon: 0, enabled: false)
    let resumed = scene.update(stored, sampleTime: 4, horizon: 0, enabled: true)
    #expect(off == .zero)
    #expect(lost == .zero)
    #expect(start == .zero)
    #expect(length(moved + lean) < 1e-9)
    #expect(held == moved)
    #expect(disabled == .zero)
    #expect(resumed == .zero)
}

@Test(arguments: [120, 1000])
func sixDofProjectionFollowsTranslationAndStopsOnReversal(rate: Int) {
    var scene = VitureScenePosition()
    var last = SIMD3<Double>.zero
    for step in 0...rate {
        let time = Double(step) / Double(rate)
        last = scene.update(SIMD3(time * 0.4, 0, 0), sampleTime: time, horizon: 0.02, enabled: true)
    }
    #expect(abs(last.x - 0.408) < 1e-6)
    let reverse = scene.update(SIMD3(0.396, 0, 0), sampleTime: 1.01, horizon: 0.02, enabled: true)
    #expect(reverse.x <= 0.396)
    let lost = scene.update(SIMD3(0.396, 0, 0), sampleTime: nil, horizon: 0.02, enabled: true)
    #expect(lost.x == 0.396)
    let resumed = scene.update(SIMD3(0.39, 0, 0), sampleTime: 1.02, horizon: 0.02, enabled: true)
    #expect(resumed.x == 0.39)
}

@Test(arguments: [-16.7, 0, 3, 10])
func vitureRecenteringUsesCalibratedGazeAtNonzeroRoll(roll: Double) {
    let degrees = Double.pi / 180
    let rotation = yawPitchQuat(yaw: 2.97, pitch: -11 * degrees)
        * simd_quatd(angle: roll * degrees, axis: SIMD3(0, 0, 1))
    let frame = ViturePose(position: SIMD3(0.14, 0.03, 0.2), orientation: rotation, timestamp: 10, isStable: true)
    let mount = ViewCalibration(pitch: 11 * degrees, roll: -0.5 * degrees)
    let center = -0.44
    let horizon = 1.5 * degrees
    let origin = VitureTracker.origin(for: frame, centerYaw: center, calibration: mount, horizon: horizon)
    let aligned = frame.rotatedYaw(by: -origin.orientation.yawPitch.yaw).orientation
    let gaze = mount.apply(to: aligned * simd_quatd(angle: horizon, axis: SIMD3(0, 0, 1)))
    #expect(abs(gaze.yawPitch.yaw - center) < 1e-9)
    #expect(origin.position == frame.position)
    #expect(origin.timestamp == frame.timestamp)
}
