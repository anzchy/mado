import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

private final class Fix1Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var boot: TimeInterval = 100
    private var awake: TimeInterval = 0
    func times() -> (TimeInterval, TimeInterval) { lock.withLock { (boot, awake) } }
    func tick(_ seconds: TimeInterval = 1) { lock.withLock { boot += seconds; awake += seconds } }
    func sleep(_ seconds: TimeInterval) { lock.withLock { boot += seconds } }
    func date() -> Date { Date(timeIntervalSince1970: 1_800_000_000 + times().0 - 100) }
}

private final class Fix1Lease: CaptureTextNoticeLease, @unchecked Sendable { func end() {} }
private final class Fix1Store: CaptureTextHandoffPort, CaptureTextNoticePort, @unchecked Sendable {
    private let lock = NSLock()
    private var nonce: UUID?
    private var beat: UInt64?
    private var state: CaptureTextNoticeState?
    private var withdrawn = false
    private var reply: CaptureTextReply?
    func writeRequest(_ request: CaptureTextRequest) -> Bool { lock.withLock { nonce = request.nonce }; return true }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ value: UUID, now: Date) { lock.withLock { if nonce == value { withdrawn = true; reply = nil; state = nil } } }
    func isWithdrawn(_ value: UUID) -> Bool { lock.withLock { nonce == value && withdrawn } }
    func writeReply(_ value: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool {
        lock.withLock { guard !withdrawn else { return false }; reply = value; return true }
    }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? {
        lock.withLock { let result = reply; reply = nil; return result }
    }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? {
        lock.withLock { state = .asking(remaining: remaining); beat = 0 }
        return Fix1Lease()
    }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { lock.withLock { state } }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool {
        lock.withLock { guard !withdrawn else { return false }; state = .resumed(createdAt: createdAt, deadline: deadline); return true }
    }
    func noticeOwnerAlive() -> Bool { true }
    func noticeBeat(nonce: UUID) -> UInt64? { lock.withLock { beat } }
    func advanceNoticeBeat(nonce: UUID) -> Bool { lock.withLock { guard let beat else { return false }; self.beat = beat + 1; return true } }
    func clearNotice(nonce: UUID) { lock.withLock { state = nil } }
    func currentNonce() -> UUID? { lock.withLock { nonce } }
    func hideBeat() { lock.withLock { beat = nil } }
    func forceStop() { lock.withLock { state = nil } }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1FrozenOrUnreadableBeatWithdrawsAndRejectsLateReply() async throws {
    for unreadable in [false, true] {
        let store = Fix1Store(), clock = Fix1Clock()
        let polls = Fix1PollCount()
        let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {
            if let nonce = store.currentNonce() {
                _ = store.beginAsking(nonce: nonce, remaining: 7)
                if unreadable { store.hideBeat() }
            }
        }, postRequest: {}, postWithdraw: {}, now: { clock.date() },
            continuousTime: { clock.times().0 }, suspendingTime: { clock.times().1 },
            poll: {
                clock.tick()
                if polls.next() == 25 { store.forceStop() }
            })
        #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(nil))
        #expect(polls.read() < 25)
        let nonce = try #require(store.currentNonce())
        #expect(store.isWithdrawn(nonce))
        #expect(!store.writeReply(CaptureTextReply(nonce: nonce, createdAt: clock.date(),
            deadline: clock.times().0 + 7, outcome: .text("late")), now: clock.date(),
            continuousTime: clock.times().0))
    }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1MovingBeatKeepsFiveMinuteNoticeAliveAcrossSleep() async throws {
    let store = Fix1Store(), clock = Fix1Clock()
    let count = Fix1PollCount()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {
        if let nonce = store.currentNonce() { _ = store.beginAsking(nonce: nonce, remaining: 7) }
    }, postRequest: {}, postWithdraw: {}, now: { clock.date() },
        continuousTime: { clock.times().0 }, suspendingTime: { clock.times().1 }, poll: {
            guard let nonce = store.currentNonce() else { return }
            let n = count.next()
            if n == 3 { clock.sleep(300) }
            if n <= 300 { #expect(store.advanceNoticeBeat(nonce: nonce)); clock.tick() }
            if n == 301 {
                let deadline = clock.times().0 + 7
                #expect(store.resume(nonce: nonce, createdAt: clock.date(), deadline: deadline))
                #expect(store.writeReply(CaptureTextReply(nonce: nonce, createdAt: clock.date(),
                    deadline: deadline, outcome: .text("cloud")), now: clock.date(),
                    continuousTime: clock.times().0))
            }
        })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .cloud("cloud"))
    #expect(count.read() >= 301)
}

private final class Fix1PollCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
    func read() -> Int { lock.withLock { value } }
}

private final class Fix1AwakeSequence: @unchecked Sendable {
    private let lock = NSLock()
    private let values: [TimeInterval]
    private var index = 0
    init(_ values: [TimeInterval]) { self.values = values }
    func next() -> TimeInterval {
        lock.withLock {
            let result = values[min(index, values.count - 1)]
            index += 1
            return result
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1InvalidOrBackwardAwakeClockFailsClosed() async {
    for values in [[TimeInterval.nan], [10, 9]] {
        let store = Fix1Store()
        let clock = Fix1Clock()
        let awake = Fix1AwakeSequence(values)
        let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {
            if let nonce = store.currentNonce() { _ = store.beginAsking(nonce: nonce, remaining: 7) }
        }, postRequest: {}, postWithdraw: {}, now: { clock.date() },
            continuousTime: { clock.times().0 }, suspendingTime: { awake.next() },
            poll: { await Task.yield() })
        #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(nil))
        if let nonce = store.currentNonce() { #expect(store.isWithdrawn(nonce)) }
    }
}
