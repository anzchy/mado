import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

private final class PausedClock1253: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 100
    func read() -> TimeInterval { lock.withLock { seconds } }
    func jumpFiveMinutes() { lock.withLock { seconds += 300 } }
    func date() -> Date { Date(timeIntervalSince1970: 1_800_000_000 + read() - 100) }
}
private actor PausedGate1253 {
    private var entered = false
    private var entrant: CheckedContinuation<Void, Never>?
    private var observed = false
    private var askingPolls = 0
    private var observer: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func signal() { entered = true; entrant?.resume(); entrant = nil }
    func waitEntered() async {
        if entered { return }
        await withCheckedContinuation { entrant = $0 }
    }
    func noteAskingPoll() {
        askingPolls += 1
        guard askingPolls >= 2 else { return }
        observed = true; observer?.resume(); observer = nil
    }
    func waitObserved() async {
        if observed { return }
        await withCheckedContinuation { observer = $0 }
    }
    func waitRelease() async { await withCheckedContinuation { release = $0 } }
    func open() { release?.resume(); release = nil }
}
private final class LeaseHolder1253: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: (any CaptureTextNoticeLease)?
    private var nonce: UUID?
    func hold(_ value: any CaptureTextNoticeLease, nonce: UUID) { lock.withLock { lease = value; self.nonce = nonce } }
    func currentNonce() -> UUID? { lock.withLock { nonce } }
    func release() { lock.withLock { let value = lease; lease = nil; return value }?.end() }
}

@Test(.timeLimit(.minutes(2))) func issue1253ClientPausesTenSecondClockDuringLongNotice() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-paused-client-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = PausedClock1253()
    let gate = PausedGate1253()
    let holder = LeaseHolder1253()
    defer { holder.release() }
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {
        guard let request = store.takeRequest(now: clock.date(), continuousTime: clock.read()),
              let lease = store.beginAsking(nonce: request.nonce, remaining: request.deadline - clock.read()) else { return }
        holder.hold(lease, nonce: request.nonce)
        await gate.signal()
        await gate.waitRelease()
        let resumedAt = clock.date()
        let deadline = clock.read() + 10
        guard store.resume(nonce: request.nonce, createdAt: resumedAt, deadline: deadline) else { return }
        let reply = CaptureTextReply(nonce: request.nonce, createdAt: resumedAt, deadline: deadline,
                                     outcome: .text("cloud"))
        _ = store.writeReply(reply, now: clock.date(), continuousTime: clock.read())
    }, postRequest: {}, postWithdraw: {}, now: { clock.date() }, continuousTime: { clock.read() },
       poll: {
           if let nonce = holder.currentNonce(), case .asking = store.noticeState(nonce: nonce) {
               await gate.noteAskingPoll()
           }
           await Task.yield()
       })
    let result = Task { await client.recognise(Data([1]), selectedAt: 100) }
    await gate.waitEntered()
    await gate.waitObserved()
    clock.jumpFiveMinutes()
    await gate.open()
    #expect(await result.value == .cloud("cloud"))
}

@Test(.timeLimit(.minutes(2))) func issue1253HelperStopsWaitingWhenMadoLeaseDies() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-dead-notice-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let clock = PausedClock1253()
    let gate = PausedGate1253()
    let holder = LeaseHolder1253()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {
        guard let request = store.takeRequest(now: clock.date(), continuousTime: clock.read()),
              let lease = store.beginAsking(nonce: request.nonce, remaining: 7) else { return }
        holder.hold(lease, nonce: request.nonce)
        await gate.signal()
    }, postRequest: {}, postWithdraw: {}, now: { clock.date() }, continuousTime: { clock.read() },
       poll: {
           if let nonce = holder.currentNonce(), case .asking = store.noticeState(nonce: nonce) {
               await gate.noteAskingPoll()
           }
           await Task.yield()
       })
    let result = Task { await client.recognise(Data([1]), selectedAt: 100) }
    await gate.waitEntered()
    await gate.waitObserved()
    clock.jumpFiveMinutes()
    holder.release() // As when Mado is killed, the kernel drops its flock.
    #expect(await result.value == .onDevice(nil))
}

private final class ResumeRace1253: CaptureTextHandoffPort, CaptureTextNoticePort, @unchecked Sendable {
    private let lock = NSLock()
    private let invalidResume: Bool
    private let liveAsking: Bool
    private var request: CaptureTextRequest?
    private var reads = 0
    init(invalidResume: Bool = false, liveAsking: Bool = false) {
        self.invalidResume = invalidResume; self.liveAsking = liveAsking
    }
    func writeRequest(_ value: CaptureTextRequest) -> Bool { lock.withLock { request = value }; return true }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) {}
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? {
        lock.withLock { request.map {
            CaptureTextReply(nonce: $0.nonce, createdAt: now, deadline: 107, outcome: .text("cloud"))
        } }
    }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? { nil }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? {
        if invalidResume { return .resumed(createdAt: capture1253RaceDate, deadline: 100) }
        let read = lock.withLock { reads += 1; return reads }
        return read == 1 ? .asking(remaining: 7) : .resumed(createdAt: capture1253RaceDate, deadline: 107)
    }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { false }
    func noticeOwnerAlive() -> Bool { liveAsking }
    func clearNotice(nonce: UUID) {}
}

@Test(.timeLimit(.minutes(2))) func issue1253LiveNoticePollsThenResumes() async {
    let store = ResumeRace1253(liveAsking: true)
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1253RaceDate },
        continuousTime: { 100 }, poll: { await Task.yield() })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .cloud("cloud"))
}

@Test(.timeLimit(.minutes(2))) func issue1253ExpiredResumedDeadlineFallsBackOnDevice() async {
    let store = ResumeRace1253(invalidResume: true)
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1253RaceDate },
        continuousTime: { 100 }, poll: { await Task.yield() })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .onDevice(.timeout))
}
private let capture1253RaceDate = Date(timeIntervalSince1970: 1_800_000_000)

private final class VanishingNotice1254: CaptureTextHandoffPort, CaptureTextNoticePort, @unchecked Sendable {
    private let lock = NSLock()
    private var request: CaptureTextRequest?
    private var reads = 0
    func writeRequest(_ value: CaptureTextRequest) -> Bool { lock.withLock { request = value }; return true }
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    func withdraw(_ nonce: UUID, now: Date) {}
    func isWithdrawn(_ nonce: UUID) -> Bool { false }
    func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    func sweep(now: Date) {}
    func clearOnHelperLaunch() {}
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? { nil }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? {
        let read = lock.withLock { reads += 1; return reads }
        return read == 1 ? .asking(remaining: 7) : nil
    }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { false }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) {}
}

@Test(.timeLimit(.minutes(2))) func issue1254VanishedConsentRestartsWorkingBeforeLocalFallback() async {
    let store = VanishingNotice1254()
    let notes = Capture1254PhaseNotes()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1253RaceDate },
        continuousTime: { 100 }, poll: { await Task.yield() })
    #expect(await client.recognise(Data([1]), selectedAt: 100,
        observeAsking: { await notes.add($0) }) == .onDevice(nil))
    #expect(await notes.read() == [true, false])
}

private actor Capture1254PhaseNotes {
    private var values: [Bool] = []
    func add(_ value: Bool) { values.append(value) }
    func read() -> [Bool] { values }
}

@Test(.timeLimit(.minutes(2))) func issue1254AskingHidesAndRestartsWorkingClock() async {
    let store = ResumeRace1253(liveAsking: true)
    let notes = Capture1254PhaseNotes()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1253RaceDate },
        continuousTime: { 100 }, poll: { await Task.yield() })
    #expect(await client.recognise(Data([1]), selectedAt: 100,
        observeAsking: { await notes.add($0) }) == .cloud("cloud"))
    #expect(await notes.read() == [true, false])
}

@Test(.timeLimit(.minutes(2))) func issue1253ResumeBetweenStateAndLeaseCheckDoesNotRefuse() async {
    let store = ResumeRace1253()
    let client = CaptureCloudTextClient(store: store, mayUseCloud: { true }, wake: {},
        postRequest: {}, postWithdraw: {}, now: { capture1253RaceDate },
        continuousTime: { 100 }, poll: { await Task.yield() })
    #expect(await client.recognise(Data([1]), selectedAt: 100) == .cloud("cloud"))
}
