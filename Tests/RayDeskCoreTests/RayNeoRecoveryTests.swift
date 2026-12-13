import Foundation
import Testing
@testable import RayDesk
@testable import RayDeskCore

private func rayNeoFrame(tick: UInt32, accelZ: Float = 1) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = 0x99
    bytes[1] = 0x65
    func store(_ value: Float, at offset: Int) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { raw in
            bytes.replaceSubrange(offset..<offset + 4, with: raw)
        }
    }
    store(accelZ, at: 12)
    store(3200, at: 32)
    store(3200, at: 36)
    store(3200, at: 52)
    withUnsafeBytes(of: tick.littleEndian) { raw in
        bytes.replaceSubrange(40..<44, with: raw)
    }
    return bytes
}

private func feed(_ imu: GlassesIMU, _ bytes: [UInt8]) {
    bytes.withUnsafeBufferPointer { imu.handle(report: $0) }
}

struct RayNeoRecoveryTests {
    @Test func attachSendsStartCommandAndWaitsForFirstSample() {
        var recovery = RayNeoRecovery()
        #expect(recovery.attached(at: 0) == .sendStartCommand)
        #expect(!recovery.isFresh(at: 0))
        #expect(recovery.poll(at: 0.2) == nil)
        #expect(recovery.poll(at: 1.19) == nil)
    }

    @Test func missingFirstSampleResendsOnlyAfterWindow() {
        var recovery = RayNeoRecovery()
        _ = recovery.attached(at: 0)
        #expect(recovery.poll(at: 1.25) == .sendStartCommand)
        #expect(recovery.poll(at: 1.5) == nil)
        #expect(recovery.poll(at: 1.76) == .sendStartCommand)
    }

    @Test func retriesGrowToCapAndNeverBecomeFrequent() {
        var recovery = RayNeoRecovery(thresholds: .init(firstSample: 1, stalledStream: 1, freshSample: 1,
                                                        retryDelay: 0.5, maximumRetryDelay: 8))
        _ = recovery.attached(at: 0)
        var attempts: [TimeInterval] = []
        var time: TimeInterval = 0
        while time < 60 {
            time += 0.05
            if recovery.poll(at: time) == .sendStartCommand { attempts.append(time) }
        }
        #expect(attempts.count == 11)
        let gaps = zip(attempts.dropFirst(), attempts).map { $0.0 - $0.1 }
        #expect(abs(attempts[0] - 1) < 0.06)
        #expect(abs(gaps[0] - 0.5) < 0.06)
        #expect(abs(gaps[1] - 1) < 0.06)
        #expect(abs(gaps[2] - 2) < 0.06)
        #expect(abs(gaps[3] - 4) < 0.06)
        #expect(gaps.suffix(4).allSatisfy { abs($0 - 8) < 0.06 })
        #expect(attempts.filter { $0 > 40 }.count == 3)
    }

    @Test func liveStreamRestartsBackoffAfterSilence() {
        var recovery = RayNeoRecovery(thresholds: .init(firstSample: 1, stalledStream: 1, freshSample: 1,
                                                        retryDelay: 0.5, maximumRetryDelay: 8))
        _ = recovery.attached(at: 0)
        #expect(recovery.poll(at: 1.05) == .sendStartCommand)
        #expect(recovery.poll(at: 1.55) == .sendStartCommand)
        recovery.sample(at: 1.6)
        #expect(recovery.poll(at: 2.5) == nil)
        #expect(recovery.poll(at: 2.62) == .sendStartCommand)
        #expect(recovery.poll(at: 2.9) == nil)
        #expect(recovery.poll(at: 3.13) == .sendStartCommand)
    }

    @Test func freshnessExpiresWithoutSamples() {
        var recovery = RayNeoRecovery()
        _ = recovery.attached(at: 0)
        recovery.sample(at: 1)
        #expect(recovery.isFresh(at: 1))
        #expect(recovery.isFresh(at: 2.5))
        #expect(!recovery.isFresh(at: 2.51))
    }

    @Test func detachStopsRetriesAndKeepsFreshnessOff() {
        var recovery = RayNeoRecovery()
        _ = recovery.attached(at: 0)
        recovery.sample(at: 1)
        recovery.detached(at: 1.1)
        #expect(!recovery.isFresh(at: 1.2))
        #expect(recovery.poll(at: 30) == nil)
        #expect(recovery.poll(at: 60) == nil)
    }

    @Test func staleEventsAreIgnored() {
        var recovery = RayNeoRecovery(thresholds: .init(firstSample: 1, stalledStream: 1, freshSample: 0.5,
                                                        retryDelay: 0.5, maximumRetryDelay: 8))
        #expect(recovery.attached(at: 10) == .sendStartCommand)
        recovery.sample(at: 10.5)
        recovery.sample(at: 9)
        #expect(recovery.isFresh(at: 10.9))
        recovery.detached(at: 8)
        #expect(recovery.poll(at: 20) == .sendStartCommand)
    }

    @Test func failedSendDoesNotBypassBackoff() {
        var recovery = RayNeoRecovery()
        _ = recovery.attached(at: 0)
        #expect(recovery.poll(at: 1.25) == .sendStartCommand)
        recovery.commandFailed(at: 1.26)
        #expect(recovery.poll(at: 1.7) == nil)
        #expect(recovery.poll(at: 1.77) == .sendStartCommand)
    }

    @Test func managerOpenFailureReopensUntilSuccess() {
        var recovery = RayNeoRecovery()
        recovery.managerOpenFailed(at: 0)
        #expect(recovery.poll(at: 0.4) == nil)
        #expect(recovery.poll(at: 0.55) == .reopenManager)
        recovery.managerOpenFailed(at: 0.56)
        #expect(recovery.poll(at: 0.9) == nil)
        #expect(recovery.poll(at: 1.6) == .reopenManager)
        recovery.managerOpenFailed(at: 1.7)
        #expect(recovery.poll(at: 3.5) == nil)
        #expect(recovery.poll(at: 3.7) == .reopenManager)
        recovery.managerOpened(at: 3.8)
        #expect(recovery.poll(at: 100) == nil)
    }

    @Test func imuReportsFreshSamplesAfterDecodedFrames() {
        let imu = GlassesIMU(filter: OrientationFilter())
        #expect(!imu.hasFreshSamples)
        #expect(!imu.isConnected)
        feed(imu, [0x00, 0x01])
        #expect(!imu.hasFreshSamples)
        feed(imu, rayNeoFrame(tick: 1_000))
        #expect(!imu.hasFreshSamples)
        feed(imu, rayNeoFrame(tick: 1_084))
        #expect(imu.hasFreshSamples)
        imu.stop()
        #expect(!imu.hasFreshSamples)
        #expect(!imu.isConnected)
        feed(imu, rayNeoFrame(tick: 1_168))
        #expect(!imu.hasFreshSamples)
    }
}

@Test func stopDuringSampleDoesNotRestoreFreshness() {
    let imu = GlassesIMU(filter: OrientationFilter())
    imu.sampleSink = { [weak imu] _ in imu?.stop() }
    feed(imu, rayNeoFrame(tick: 1_000))
    feed(imu, rayNeoFrame(tick: 1_084))
    #expect(!imu.hasFreshSamples)
}
