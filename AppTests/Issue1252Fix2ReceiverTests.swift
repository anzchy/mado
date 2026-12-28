import Foundation
import Testing
import MadoApplication

private final class BlockingCaptureStore1252: CaptureTextHandoffPort, @unchecked Sendable {
    private let lock = NSLock()
    private var sweeps = 0
    func writeRequest(_ request: CaptureTextRequest) -> Bool { false }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? {
        Thread.sleep(forTimeInterval: 0.4)
        return nil
    }
    func withdraw(_ nonce: UUID, now: Date) {}
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) { lock.withLock { sweeps += 1 } }
    func clearOnHelperLaunch() {}
    func sweepCount() -> Int { lock.withLock { sweeps } }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2ReceiverClaimDoesNotBlockMainActor() {
    let receiver = CaptureTextReceiver.shared
    let old = receiver.store
    let blocking = BlockingCaptureStore1252()
    receiver.store = blocking
    defer { receiver.store = old }
    let start = ContinuousClock.now
    receiver.receive()
    #expect(start.duration(to: .now) < .milliseconds(200))
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2MadoStartupSweepsWithoutClaim() async {
    let receiver = CaptureTextReceiver.shared
    let old = receiver.store
    let blocking = BlockingCaptureStore1252()
    receiver.store = blocking
    defer { receiver.store = old }
    CaptureTextReceiver.start()
    for _ in 0..<10_000 {
        if blocking.sweepCount() > 0 { break }
        await Task.yield()
    }
    #expect(blocking.sweepCount() > 0)
}
