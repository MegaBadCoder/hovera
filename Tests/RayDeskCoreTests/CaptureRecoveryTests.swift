import Testing
@testable import RayDesk

struct CaptureRecoveryTests {
    @Test func firstFrameMakesCaptureLiveAndDisarmsTimeout() {
        var recovery = CaptureRecovery()
        let attempt = recovery.start()
        #expect(!recovery.isLive)
        let accepted = recovery.receiveFrame(from: attempt)
        #expect(accepted)
        #expect(recovery.isLive)
        #expect(recovery.fail(attempt, because: .firstFrameTimeout) == nil)
        #expect(recovery.isLive)
    }

    @Test func firstFrameTimeoutRetiresAttemptAndStartsOnlyOneRetry() throws {
        var recovery = CaptureRecovery()
        let first = recovery.start()
        #expect(recovery.fail(first, because: .firstFrameTimeout) == 1)
        #expect(recovery.fail(first, because: .streamError) == nil)
        let frameAfterTimeout = recovery.receiveFrame(from: first)
        #expect(!frameAfterTimeout)
        let retry = recovery.retry(after: first)
        let second = try #require(retry)
        #expect(recovery.retry(after: first) == nil)
        let frameFromOldStream = recovery.receiveFrame(from: first)
        let frameFromNewStream = recovery.receiveFrame(from: second)
        #expect(!frameFromOldStream)
        #expect(frameFromNewStream)
        #expect(recovery.isLive)
    }

    @Test func startFailuresBackOffAndFirstFrameResetsDelay() throws {
        var recovery = CaptureRecovery()
        var attempt = recovery.start()
        for delay in [1.0, 2, 4, 8, 8] {
            #expect(recovery.fail(attempt, because: .streamError) == delay)
            let failed = attempt
            let retry = recovery.retry(after: failed)
            attempt = try #require(retry)
        }
        let accepted = recovery.receiveFrame(from: attempt)
        #expect(accepted)
        #expect(recovery.fail(attempt, because: .streamError) == 1)
        #expect(!recovery.isLive)
        let frameAfterFailure = recovery.receiveFrame(from: attempt)
        #expect(!frameAfterFailure)
    }

    @Test func stopDiscardsPendingRetryAndLateCallbacksAcrossRestart() {
        var recovery = CaptureRecovery()
        let first = recovery.start()
        #expect(recovery.fail(first, because: .streamError) == 1)
        recovery.stop()
        #expect(recovery.retry(after: first) == nil)
        let frameWhileStopped = recovery.receiveFrame(from: first)
        #expect(!frameWhileStopped)

        let second = recovery.start()
        let frameAfterRestart = recovery.receiveFrame(from: second)
        #expect(frameAfterRestart)
        #expect(recovery.fail(first, because: .streamError) == nil)
        #expect(recovery.isLive)
        recovery.stop()
        #expect(!recovery.isLive)
        let frameAfterStop = recovery.receiveFrame(from: second)
        #expect(!frameAfterStop)
        #expect(recovery.fail(second, because: .firstFrameTimeout) == nil)
    }

    @Test func startingAgainInvalidatesAnUnfinishedAttempt() {
        var recovery = CaptureRecovery()
        let first = recovery.start()
        let second = recovery.start()
        #expect(!recovery.acceptsEvents(from: first))
        #expect(recovery.acceptsEvents(from: second))
        #expect(recovery.fail(first, because: .streamError) == nil)
        let frameFromNewStream = recovery.receiveFrame(from: second)
        #expect(frameFromNewStream)
    }
}
