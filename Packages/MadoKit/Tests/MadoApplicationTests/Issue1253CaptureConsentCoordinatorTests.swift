import Foundation
import Testing
import MadoApplication

private actor ConsentPreferences1253: CloudRecognitionPreferencePort {
    var enabled = true
    var record = CloudRecognitionConsentRecord(granted: true, date: Date(timeIntervalSince1970: 1_700_000_000))
    var answer: CaptureConsentAnswer = .notAsked
    var owner: UUID?
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ value: Bool) async { enabled = value }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async { record = value }
    func captureConsentAnswer() async -> CaptureConsentAnswer { answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value; owner = nil }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer, ownedBy token: UUID) async {
        answer = value; owner = token
    }
    func restoreCaptureConsentAnswer(ifOwnedBy token: UUID) async -> Bool {
        guard owner == token else { return false }
        answer = .notAsked; owner = nil; return true
    }
}
private actor ConsentKeys1253: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fixture", secretKey: "fixture") }
}
private actor LegacyAnswerPort1253: CloudRecognitionPreferencePort {
    var answer: CaptureConsentAnswer = .notAsked
    func isEnabled() async -> Bool { true }
    func setEnabled(_ enabled: Bool) async {}
    func consentRecord() async -> CloudRecognitionConsentRecord? { nil }
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async {}
    func captureConsentAnswer() async -> CaptureConsentAnswer { answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1LegacyPreferencePortCannotClaimRollbackOwnership() async {
    let port = LegacyAnswerPort1253()
    await port.setCaptureConsentAnswer(.included, ownedBy: UUID())
    #expect(await port.captureConsentAnswer() == .included)
    #expect(!(await port.restoreCaptureConsentAnswer(ifOwnedBy: UUID())))
    let notice: any CaptureTextNoticePort = ConsentNotice1253()
    #expect(!notice.advanceNoticeBeat(nonce: UUID()))
}
private final class ConsentLease1253: CaptureTextNoticeLease, @unchecked Sendable {
    private let lock = NSLock()
    private var held = true
    func end() { lock.withLock { held = false } }
    func isHeld() -> Bool { lock.withLock { held } }
}
private final class ConsentNotice1253: CaptureTextNoticePort, @unchecked Sendable {
    private let lock = NSLock()
    private var state: CaptureTextNoticeState?
    private let lease = ConsentLease1253()
    private let onResume: @Sendable () -> Bool
    init(onResume: @escaping @Sendable () -> Bool = { true }) { self.onResume = onResume }
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? {
        lock.withLock { state = .asking(remaining: remaining) }
        return lease
    }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { lock.withLock { state } }
    func hasLease() -> Bool { lease.isHeld() }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool {
        guard onResume() else { return false }
        lock.withLock { state = .resumed(createdAt: createdAt, deadline: deadline) }
        return true
    }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) { lock.withLock { state = nil } }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix4QuitDismissalLeavesNoAnswerOrLease() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let gate = ConsentGate1253()
    let notice = ConsentNotice1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: notice, now: { clock.date() }, continuousTime: { clock.seconds() },
        present: { _ in await gate.present() }, didChange: {}, isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    let result = Task { await coordinator.prepare(request) }
    await gate.waitPresented()
    #expect(notice.hasLease())
    await gate.choose(.dismiss)
    guard case .refused = await result.value else { Issue.record("quit dismissal continued"); return }
    #expect(await preferences.captureConsentAnswer() == .notAsked)
    #expect(notice.noticeState(nonce: request.nonce) == nil)
    #expect(!notice.hasLease())
}

@Test(.timeLimit(.minutes(2))) func issue1253WithdrawalDuringAnswerCommitClearsTheTentativeAnswer() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let withdrawn = Withdrawal1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: ConsentNotice1253(), now: { clock.date() }, continuousTime: { clock.seconds() },
        present: { _ in .agree }, didChange: { withdrawn.set() }, isWithdrawn: { _ in withdrawn.get() })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    guard case .refused = await coordinator.prepare(request) else { Issue.record("withdrawn answer continued"); return }
    #expect(await preferences.captureConsentAnswer() == .notAsked)
}

@Test(.timeLimit(.minutes(2))) func issue1253ResumeFailureClearsTentativeAnswer() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: ConsentNotice1253(onResume: { false }), now: { clock.date() },
        continuousTime: { clock.seconds() }, present: { _ in .agree }, didChange: {},
        isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    guard case .refused = await coordinator.prepare(request) else { Issue.record("failed resume continued"); return }
    #expect(await preferences.captureConsentAnswer() == .notAsked)
}

@Test(.timeLimit(.minutes(2))) func issue1253WithdrawalDuringResumeClearsTentativeAnswer() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let withdrawn = Withdrawal1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: ConsentNotice1253(onResume: { withdrawn.set(); return true }), now: { clock.date() },
        continuousTime: { clock.seconds() }, present: { _ in .agree }, didChange: {},
        isWithdrawn: { _ in withdrawn.get() })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    guard case .refused = await coordinator.prepare(request) else { Issue.record("withdrawn resume continued"); return }
    #expect(await preferences.captureConsentAnswer() == .notAsked)
}
private final class ConsentClock1253: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 100
    func advance() { lock.withLock { value += 300 } }
    func seconds() -> TimeInterval { lock.withLock { value } }
    func date() -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds() - 100) }
}
private actor ConsentGate1253 {
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var answer: CheckedContinuation<CaptureConsentChoice, Never>?
    func present() async -> CaptureConsentChoice {
        entered = true; waiter?.resume(); waiter = nil
        return await withCheckedContinuation { answer = $0 }
    }
    func waitPresented() async {
        if entered { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func choose(_ value: CaptureConsentChoice) { answer?.resume(returning: value); answer = nil }
}
private final class Withdrawal1253: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func get() -> Bool { lock.withLock { value } }
}

private actor Fix1ChangeGate {
    private var entered: CheckedContinuation<Void, Never>?
    private var pending: CheckedContinuation<Void, Never>?
    private var didEnter = false
    func waitInside() async {
        if didEnter { return }
        didEnter = true; entered?.resume(); entered = nil
        await withCheckedContinuation { pending = $0 }
    }
    func waitEntered() async {
        if didEnter { return }
        await withCheckedContinuation { entered = $0 }
    }
    func open() { pending?.resume(); pending = nil }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1SettingsAnswerSurvivesWithdrawalDuringRefresh() async {
    for settingsAnswer in [CaptureConsentAnswer.included, .declined] {
        let preferences = ConsentPreferences1253(), clock = ConsentClock1253()
        let withdrawn = Withdrawal1253(), gate = Fix1ChangeGate()
        let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
            notice: ConsentNotice1253(), now: { clock.date() }, continuousTime: { clock.seconds() },
            present: { _ in .agree }, didChange: { await gate.waitInside() },
            isWithdrawn: { _ in withdrawn.get() })
        let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
        let task = Task { await coordinator.prepare(request) }
        await gate.waitEntered()
        await preferences.setCaptureConsentAnswer(settingsAnswer)
        withdrawn.set()
        await gate.open()
        guard case .refused = await task.value else { Issue.record("withdrawal continued"); continue }
        #expect(await preferences.captureConsentAnswer() == settingsAnswer)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1253ConsentDecisionCasesKeepViewerAndPauseTime() async {
    for choice in [CaptureConsentChoice.agree, .decline, .dismiss] {
        let preferences = ConsentPreferences1253()
        let before = await preferences.consentRecord()
        let notice = ConsentNotice1253()
        let clock = ConsentClock1253()
        let gate = ConsentGate1253()
        let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
            notice: notice, now: { clock.date() }, continuousTime: { clock.seconds() },
            present: { _ in await gate.present() }, didChange: {}, isWithdrawn: { _ in false })
        let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
        let result = Task { await coordinator.prepare(request) }
        await gate.waitPresented()
        clock.advance()
        await gate.choose(choice)
        let decision = await result.value
        switch choice {
        case .agree:
            guard case .ready(let resumed) = decision else { Issue.record("agreement was refused"); continue }
            #expect(resumed.deadline == 407)
            #expect(resumed.createdAt == clock.date())
            #expect(await preferences.captureConsentAnswer() == .included)
        case .decline:
            guard case .refused = decision else { Issue.record("decline did not refuse"); continue }
            #expect(await preferences.captureConsentAnswer() == .declined)
        case .dismiss:
            guard case .refused = decision else { Issue.record("dismiss did not refuse"); continue }
            #expect(await preferences.captureConsentAnswer() == .notAsked)
        }
        #expect(await preferences.consentRecord() == before)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1253AnswerAfterWithdrawalStoresNothing() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let gate = ConsentGate1253()
    let withdrawn = Withdrawal1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: ConsentNotice1253(), now: { clock.date() }, continuousTime: { clock.seconds() },
        present: { _ in await gate.present() }, didChange: {}, isWithdrawn: { _ in withdrawn.get() })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    let result = Task { await coordinator.prepare(request) }
    await gate.waitPresented()
    withdrawn.set()
    await gate.choose(.agree)
    guard case .refused = await result.value else { Issue.record("withdrawal did not refuse"); return }
    #expect(await preferences.captureConsentAnswer() == .notAsked)
}

@Test(.timeLimit(.minutes(2))) func issue1253DeclineNeverUploadsEvenIfSettingsAgreedDuringNotice() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let gate = ConsentGate1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: ConsentNotice1253(), now: { clock.date() }, continuousTime: { clock.seconds() },
        present: { _ in await gate.present() }, didChange: {}, isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    let result = Task { await coordinator.prepare(request) }
    await gate.waitPresented()
    await preferences.setCaptureConsentAnswer(.included)
    await gate.choose(.decline)
    guard case .refused = await result.value else { Issue.record("explicit decline uploaded"); return }
    #expect(await preferences.captureConsentAnswer() == .included)
}

private final class ContendedNotice1253: CaptureTextNoticePort, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts = 0
    func count() -> Int { lock.withLock { attempts } }
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? {
        let number = lock.withLock { attempts += 1; return attempts }
        return number == 1 ? nil : ConsentLease1253()
    }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { nil }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { true }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) {}
}
private final class PresentationCount1253: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    func read() -> Int { lock.withLock { value } }
}

@Test(.timeLimit(.minutes(2))) func issue1253NewCaptureRetriesNoticeAfterOldCopyReleasesLease() async {
    let preferences = ConsentPreferences1253()
    let clock = ConsentClock1253()
    let notice = ContendedNotice1253()
    let shown = PresentationCount1253()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ConsentKeys1253(),
        notice: notice, now: { clock.date() }, continuousTime: { clock.seconds() },
        present: { _ in shown.add(); return .dismiss }, didChange: {}, isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: clock.date(), deadline: 107, png: Data([1]))
    guard case .refused = await coordinator.prepare(request) else { Issue.record("dismiss did not refuse"); return }
    #expect(notice.count() == 2)
    #expect(shown.read() == 1)
}
