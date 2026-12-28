import Foundation
import Testing
import MadoApplication

private final class BlockingCaptureStore1252: CaptureTextHandoffPort, @unchecked Sendable {
    private let lock = NSLock()
    private let releaseClaim = DispatchSemaphore(value: 0)
    private var sweeps = 0
    private var claimFinished = false
    func writeRequest(_ request: CaptureTextRequest) -> Bool { false }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? {
        releaseClaim.wait()
        lock.withLock { claimFinished = true }
        return nil
    }
    func withdraw(_ nonce: UUID, now: Date) {}
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) { lock.withLock { sweeps += 1 } }
    func clearOnHelperLaunch() {}
    func sweepCount() -> Int { lock.withLock { sweeps } }
    func didFinishClaim() -> Bool { lock.withLock { claimFinished } }
    func unblockClaim() { releaseClaim.signal() }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2ReceiverClaimDoesNotBlockMainActor() {
    let receiver = CaptureTextReceiver.shared
    let old = receiver.store
    let blocking = BlockingCaptureStore1252()
    receiver.store = blocking
    defer { receiver.store = old }
    receiver.receive()
    #expect(!blocking.didFinishClaim())
    blocking.unblockClaim()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2MadoStartupSweepsWithoutClaim() async {
    let receiver = CaptureTextReceiver.shared
    let old = receiver.store
    let blocking = BlockingCaptureStore1252()
    receiver.store = blocking
    defer { receiver.store = old }
    CaptureTextReceiver.start()
    blocking.unblockClaim()
    for _ in 0..<10_000 {
        if blocking.sweepCount() > 0 { break }
        await Task.yield()
    }
    #expect(blocking.sweepCount() > 0)
}
