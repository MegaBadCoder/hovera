import Testing
import simd
import RayDeskCore
@testable import RayDesk

@Suite struct FastTurnTests {
    let period = 1.0 / 120
    let axis = SIMD3<Double>(0, 1, 0)
    let fov = Float(29.597147 * Double.pi / 180)
    let now = 100.0
    let lead = 0.0332

    private var state: AsyncReprojection.State {
        var value = AsyncReprojection.State()
        value.external = true
        value.lastPresentedTime = now - period
        value.sampleTime = value.lastPresentedTime - lead
        return value
    }

    private func source(rate: Double?, stable: Bool = true) -> ReprojectionPoseSource {
        ReprojectionPoseSource(external: true, predictsFromOrientation: true) { target in
            ReprojectionPose(orientation: simd_quatd(angle: 0, axis: axis), horizon: min(0.05, target - now),
                             isStable: stable, sampleTime: now, maximumPredictionHorizon: 0.05,
                             bodyAngularVelocity: rate.map { axis * $0 })
        }
    }

    @Test(arguments: [-1.0, 1.0])
    func coversBothEdgesDuringFastYaw(direction: Double) throws {
        let rate = direction * 2.67446 * Double.pi / 180 / period
        let scene = try #require(state.sceneOrientation(at: now, refreshPeriod: period, scanout: true,
                                                       source: source(rate: rate), calibration: ViewCalibration()))
        let top = simd_quatd(angle: rate * (period + lead), axis: axis)
        let bottom = simd_quatd(angle: rate * (2 * period + lead), axis: axis)
        let warp = RotationalReprojection(scene: scene, displayTop: top, displayBottom: bottom,
                                          verticalFOV: fov, aspect: 1.6, overscan: SIMD2(1.25, 1.25))
        let original = RotationalReprojection(scene: simd_quatd(angle: rate * period, axis: axis),
                                              displayTop: top, displayBottom: bottom,
                                              verticalFOV: fov, aspect: 1.6, overscan: SIMD2(1.25, 1.25))
        #expect(!original.coversDisplayCorners)
        #expect(warp.coversDisplayCorners)
        for row in [Float(0), 0.5, 1] {
            for column in [Float(0), 1] {
                #expect(warp.textureCoordinate(at: SIMD2(column, row)) != nil)
            }
        }
    }

    @Test func preservesCalibrationAndRespectsTrackerLimit() throws {
        let calibration = ViewCalibration(yaw: 0.2, pitch: -0.1, roll: 0.3)
        for interval in [period, 1.0 / 60] {
            for scanout in [false, true] {
                let scene = try #require(state.sceneOrientation(at: now, refreshPeriod: interval, scanout: scanout,
                                                               source: source(rate: 4), calibration: calibration))
                let horizon = min(0.05, lead + interval * (scanout ? 1.5 : 1))
                let expected = calibration.apply(to: simd_quatd(angle: 4 * horizon, axis: axis))
                #expect(length(scene.vector - expected.vector) < 1e-9)
            }
        }
    }

    @Test func fallsBackForStaleTimingOrUntrustedGyro() {
        for sample in [source(rate: nil), source(rate: .nan), source(rate: 4, stable: false)] {
            #expect(state.sceneOrientation(at: now, refreshPeriod: period, scanout: true,
                                           source: sample, calibration: ViewCalibration()) == nil)
        }
        #expect(state.sceneOrientation(at: now + 1, refreshPeriod: period, scanout: true,
                                       source: source(rate: 4), calibration: ViewCalibration()) == nil)
    }
}
