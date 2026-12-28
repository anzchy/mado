import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

private actor ZeroNetworkPreferences1253: CloudRecognitionPreferencePort {
    var answer: CaptureConsentAnswer = .notAsked
    func isEnabled() async -> Bool { true }
    func setEnabled(_ value: Bool) async {}
    func consentRecord() async -> CloudRecognitionConsentRecord? {
        .init(granted: true, date: Date(timeIntervalSince1970: 1_800_000_000))
    }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async {}
    func captureConsentAnswer() async -> CaptureConsentAnswer { answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value }
}
private actor ZeroNetworkKeys1253: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fixture", secretKey: "fixture") }
}
private actor ZeroNetworkOnline1253: NetworkReachabilityPort {
    func isOnline() async -> Bool { true }
}
private actor ZeroNetworkTransport1253: HTTPTransport {
    private var requests = 0
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        requests += 1
        throw URLError(.cannotConnectToHost)
    }
    func count() -> Int { requests }
}
private final class ZeroNetworkLease1253: CaptureTextNoticeLease, @unchecked Sendable {
    func end() {}
}
private struct ZeroNetworkNotice1253: CaptureTextNoticePort {
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? { ZeroNetworkLease1253() }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { nil }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { true }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) {}
}
private final class ZeroNetworkWithdrawal1253: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func get() -> Bool { lock.withLock { value } }
}

@Test(.timeLimit(.minutes(2))) func issue1253UnansweredDeclinedClosedQuitAndWithdrawnNeverReachTransport() async {
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: instant, deadline: 107,
                                     png: BaiduTextRecognitionSample.png)
    for answer in [CaptureConsentAnswer.notAsked, .declined] {
        let preferences = ZeroNetworkPreferences1253()
        await preferences.setCaptureConsentAnswer(answer)
        let transport = ZeroNetworkTransport1253()
        let policy = CaptureCloudTextPolicy(preferences: preferences, credentials: ZeroNetworkKeys1253(),
            reachability: ZeroNetworkOnline1253(), cloud: BaiduTextRecognitionProvider(transport: transport),
            now: { instant }, continuousTime: { 100 }, isWithdrawn: { _ in false })
        #expect(await policy.recognise(request) == .refused)
        #expect(await transport.count() == 0)
    }

    for ending in ["closed", "quit", "withdrawn", "answered-after-withdrawal"] {
        let preferences = ZeroNetworkPreferences1253()
        let transport = ZeroNetworkTransport1253()
        let withdrawn = ZeroNetworkWithdrawal1253()
        let policy = CaptureCloudTextPolicy(preferences: preferences, credentials: ZeroNetworkKeys1253(),
            reachability: ZeroNetworkOnline1253(), cloud: BaiduTextRecognitionProvider(transport: transport),
            now: { instant }, continuousTime: { 100 }, isWithdrawn: { _ in withdrawn.get() })
        let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: ZeroNetworkKeys1253(),
            notice: ZeroNetworkNotice1253(), now: { instant }, continuousTime: { 100 },
            present: { _ in
                if ending == "quit" { withUnsafeCurrentTask { $0?.cancel() } }
                if ending == "withdrawn" || ending == "answered-after-withdrawal" { withdrawn.set() }
                return ending == "answered-after-withdrawal" ? .agree : .dismiss
            }, didChange: {}, isWithdrawn: { _ in withdrawn.get() })
        let decision = await Task { await coordinator.prepare(request) }.value
        if case .ready(let accepted) = decision { _ = await policy.recognise(accepted) }
        else { guard case .refused = decision else { Issue.record("unexpected decision"); continue } }
        #expect(await transport.count() == 0, "\(ending) reached HTTP transport")
        #expect(await preferences.captureConsentAnswer() == .notAsked)
    }
}
