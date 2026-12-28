import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

private final class Capture1252Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 100
    func read() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value += seconds }
}
private final class Capture1252Count: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); defer { lock.unlock() }; value += 1 }
    func read() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}
private let capture1252ClientNow = Date(timeIntervalSince1970: 1_800_000_000)
private final class HeldWrite1252: CaptureTextHandoffPort, @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var withdrawn = false
    private var withdrawalWaiter: CheckedContinuation<Void, Never>?
    private var finished = false
    private var withdrewDuringWrite = false
    func writeRequest(_ request: CaptureTextRequest) -> Bool {
        let ready = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            entered = true
            let ready = waiter
            waiter = nil
            return ready
        }
        ready?.resume()
        release.wait()
        lock.withLock { finished = true }
        return true
    }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) {
        let ready = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            withdrawn = true
            withdrewDuringWrite = withdrewDuringWrite || !finished
            let ready = withdrawalWaiter
            withdrawalWaiter = nil
            return ready
        }
        release.signal()
        ready?.resume()
    }
    func isWithdrawn(_ nonce: UUID) -> Bool { lock.withLock { withdrawn } }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if entered { return true }
                waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
    func didWithdraw() -> Bool { lock.withLock { withdrawn } }
    func didWithdrawDuringWrite() -> Bool { lock.withLock { withdrewDuringWrite } }
    func waitUntilWithdrawn() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if withdrawn { return true }
                withdrawalWaiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2QuitDrainWaitsForWithdrawalDuringWrite() async {
    let store = HeldWrite1252()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1252ClientNow },
        continuousTime: { 100 }, poll: { await Task.yield() })
    let run = Task { await client.recognise(Data([1]), selectedAt: 100) }
    await store.waitUntilEntered()
    run.cancel()
    await store.waitUntilWithdrawn()
    await CaptureTextWithdrawalQueue.shared.drain()
    #expect(store.didWithdraw())
    #expect(store.didWithdrawDuringWrite())
    _ = await run.value
}
private final class ExpiredWrite1252: CaptureTextHandoffPort, @unchecked Sendable {
    let clock: Capture1252Clock
    init(clock: Capture1252Clock) { self.clock = clock }
    func writeRequest(_ request: CaptureTextRequest) -> Bool { clock.advance(11); return false }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) {}
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix2FailedWriteAfterDeadlineReportsTimeout() async {
    let clock = Capture1252Clock()
    let client = capture1252Client(store: ExpiredWrite1252(clock: clock), available: true, clock: clock, wake: {})
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
}
private final class SlowWithdrawal1252: CaptureTextHandoffPort, @unchecked Sendable {
    private let lock = NSLock()
    private let releaseWithdrawal = NSCondition()
    private var withdrawalOpened = false
    private var withdrawalFinished = false
    func writeRequest(_ request: CaptureTextRequest) -> Bool { true }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) {
        releaseWithdrawal.lock()
        while !withdrawalOpened { releaseWithdrawal.wait() }
        releaseWithdrawal.unlock()
        lock.withLock { withdrawalFinished = true }
    }
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func didFinishWithdrawal() -> Bool { lock.withLock { withdrawalFinished } }
    func unblockWithdrawal() {
        releaseWithdrawal.lock()
        withdrawalOpened = true
        releaseWithdrawal.broadcast()
        releaseWithdrawal.unlock()
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix2CancellationDoesNotWaitForRequestLockOnMainActor() async {
    let posted = Capture1252Count()
    let store = SlowWithdrawal1252()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: { posted.add() }, postWithdraw: {}, now: { capture1252ClientNow },
        continuousTime: { 100 }, poll: { try? await Task.sleep(for: .milliseconds(10)) })
    let run = Task { await client.recognise(Data([1]), selectedAt: 100) }
    for _ in 0..<10_000 {
        if posted.read() > 0 { break }
        await Task.yield()
    }
    run.cancel()
    #expect(!store.didFinishWithdrawal())
    store.unblockWithdrawal()
    _ = await run.value
    await CaptureTextWithdrawalQueue.shared.drain()
    #expect(store.didFinishWithdrawal())
}
private final class DelayedReply1252: CaptureTextHandoffPort, @unchecked Sendable {
    let clock: Capture1252Clock
    private var request: CaptureTextRequest?
    private let lock = NSLock()
    private(set) var withdrawals = 0
    init(clock: Capture1252Clock) { self.clock = clock }
    func writeRequest(_ value: CaptureTextRequest) -> Bool { lock.withLock { request = value }; return true }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) { lock.withLock { withdrawals += 1 } }
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? {
        clock.advance(11)
        return lock.withLock { request.map {
            CaptureTextReply(nonce: $0.nonce, createdAt: $0.createdAt, deadline: $0.deadline, outcome: .text("late"))
        } }
    }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func withdrawalCount() -> Int { lock.withLock { withdrawals } }
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix2ReplyClaimCrossingDeadlineTimesOut() async {
    let clock = Capture1252Clock()
    let store = DelayedReply1252(clock: clock)
    let client = capture1252Client(store: store, available: true, clock: clock, wake: {})
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
    #expect(store.withdrawalCount() > 0)
}
private func capture1252Client(store: (any CaptureTextHandoffPort)?, available: Bool,
                               clock: Capture1252Clock, wake: @escaping @Sendable () async throws -> Void,
                               posts: Capture1252Count = Capture1252Count(),
                               withdrawals: Capture1252Count = Capture1252Count()) -> CaptureCloudTextClient {
    CaptureCloudTextClient(store: store, mayUseCloud: { available }, wake: wake,
        postRequest: { posts.add() }, postWithdraw: { withdrawals.add() }, now: { capture1252ClientNow },
        continuousTime: { clock.read() }, poll: { clock.advance(0.01); await Task.yield() })
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientFalseAdvisoryNeverWritesOrLaunches() async {
    let clock = Capture1252Clock()
    let wakes = Capture1252Count()
    let posts = Capture1252Count()
    let client = capture1252Client(store: nil, available: false, clock: clock,
        wake: { wakes.add() }, posts: posts)
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(nil))
    #expect(wakes.read() == 0)
    #expect(posts.read() == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientReturnsOnlyMatchingCloudReply() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let client = capture1252Client(store: store, available: true, clock: clock, wake: {
        guard let request = store.takeRequest(now: capture1252ClientNow, continuousTime: clock.read()) else { return }
        let wrong = CaptureTextReply(nonce: UUID(), createdAt: capture1252ClientNow,
                                     deadline: request.deadline, outcome: .text("wrong"))
        _ = store.writeReply(wrong, now: capture1252ClientNow, continuousTime: clock.read())
        let correct = CaptureTextReply(nonce: request.nonce, createdAt: capture1252ClientNow,
                                       deadline: request.deadline, outcome: .text("cloud text"))
        _ = store.writeReply(correct, now: capture1252ClientNow, continuousTime: clock.read())
    })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .cloud("cloud text"))
    #expect(store.takeReply(nonce: UUID(), now: capture1252ClientNow, continuousTime: clock.read()) == nil)
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientTimesOutFromSelectionAndWithdraws() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let requests = Capture1252Count()
    let withdrawals = Capture1252Count()
    let client = capture1252Client(store: store, available: true, clock: clock,
        wake: { try await Task.sleep(for: .seconds(30)) }, posts: requests, withdrawals: withdrawals)
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
    #expect(clock.read() >= 110)
    #expect(requests.read() == 1)
    #expect(withdrawals.read() == 1)
    #expect(store.takeRequest(now: capture1252ClientNow, continuousTime: 100) == nil)
}

private struct Capture1252Unreachable: Error {}
@Test(.timeLimit(.minutes(2))) func issue1252ClientUnreachableMadoFallsBackAndWithdraws() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let client = capture1252Client(store: store, available: true, clock: clock,
        wake: { throw Capture1252Unreachable() })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.failure))
    #expect(store.takeRequest(now: capture1252ClientNow, continuousTime: 100) == nil)
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientWrongNonceNeverBecomesResult() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let client = capture1252Client(store: store, available: true, clock: clock, wake: {
        guard let request = store.takeRequest(now: capture1252ClientNow, continuousTime: clock.read()) else { return }
        let wrong = CaptureTextReply(nonce: UUID(), createdAt: capture1252ClientNow,
                                     deadline: request.deadline, outcome: .text("wrong"))
        _ = store.writeReply(wrong, now: capture1252ClientNow, continuousTime: clock.read())
    })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientMadoGoneAfterClaimStillEndsAtDeadline() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let client = capture1252Client(store: store, available: true, clock: clock, wake: {
        _ = store.takeRequest(now: capture1252ClientNow, continuousTime: clock.read())
    })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
    #expect(clock.read() >= 110)
}

@Test(.timeLimit(.minutes(2))) func issue1252ClientCancellationWithdrawsClaimAndRejectsLateReply() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-client-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = Capture1252Clock()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1252ClientNow },
        continuousTime: { clock.read() }, poll: { try? await Task.sleep(for: .milliseconds(10)) })
    let run = Task { await client.recognise(Data([1]), selectedAt: 100) }
    var claimed: CaptureTextRequest?
    for _ in 0..<10_000 {
        claimed = store.takeRequest(now: capture1252ClientNow, continuousTime: clock.read())
        if claimed != nil { break }
        await Task.yield()
    }
    let request = try #require(claimed)
    run.cancel()
    _ = await run.value
    #expect(store.isWithdrawn(request.nonce))
    let late = CaptureTextReply(nonce: request.nonce, createdAt: capture1252ClientNow,
                                deadline: request.deadline, outcome: .text("late"))
    #expect(!store.writeReply(late, now: capture1252ClientNow, continuousTime: 100))
    #expect(store.takeReply(nonce: request.nonce, now: capture1252ClientNow, continuousTime: 100) == nil)
}
