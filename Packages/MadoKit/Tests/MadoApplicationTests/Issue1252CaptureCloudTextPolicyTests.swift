import Foundation
import Testing
import MadoApplication

private actor Capture1252Preferences: CloudRecognitionPreferencePort {
    var enabled: Bool
    var record: CloudRecognitionConsentRecord?
    init(enabled: Bool, record: CloudRecognitionConsentRecord?) { self.enabled = enabled; self.record = record }
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ enabled: Bool) async { self.enabled = enabled }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async { self.record = record }
}
private actor Capture1252Keys: CloudCredentialStore {
    var value: CloudCredentials?
    init(_ value: CloudCredentials?) { self.value = value }
    func credentials() async -> CloudCredentials? { value }
}
private actor Capture1252Network: NetworkReachabilityPort {
    var online: Bool
    init(_ online: Bool) { self.online = online }
    func isOnline() async -> Bool { online }
}
private actor Capture1252Cloud: CloudTextRecognitionProviding {
    var count = 0
    var error: TextRecognitionError?
    func setError(_ error: TextRecognitionError?) { self.error = error }
    func recognise(_ image: Data, credentials: CloudCredentials) async throws(TextRecognitionError) -> String {
        count += 1
        if let error { throw error }
        return "cloud text"
    }
}
private final class Capture1252Withdrawal: @unchecked Sendable {
    private let lock = NSLock()
    private var withdrawn = false
    func set(_ value: Bool) { lock.lock(); defer { lock.unlock() }; withdrawn = value }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return withdrawn }
}
private let capture1252Now = Date(timeIntervalSince1970: 1_800_000_000)
private func capture1252Policy(enabled: Bool = true, includesCaptures: Bool = true,
                               keys: CloudCredentials? = CloudCredentials(apiKey: "test", secretKey: "test"),
                               online: Bool = true, withdrawn: Capture1252Withdrawal = Capture1252Withdrawal())
    -> (CaptureCloudTextPolicy, Capture1252Cloud, Capture1252Preferences) {
    let preferences = Capture1252Preferences(enabled: enabled,
        record: CloudRecognitionConsentRecord(granted: true, date: capture1252Now, includesCaptures: includesCaptures))
    let cloud = Capture1252Cloud()
    let policy = CaptureCloudTextPolicy(preferences: preferences, credentials: Capture1252Keys(keys),
        reachability: Capture1252Network(online), cloud: cloud, now: { capture1252Now },
        continuousTime: { 100 }, isWithdrawn: { _ in withdrawn.get() })
    return (policy, cloud, preferences)
}
private func capture1252Request(deadline: TimeInterval = 110) -> CaptureTextRequest {
    CaptureTextRequest(createdAt: capture1252Now, deadline: deadline, png: Data([137, 80, 78, 71]))
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyUploadsOnlyWithFreshCaptureConsent() async {
    let (policy, cloud, _) = capture1252Policy()
    #expect(await policy.recognise(capture1252Request()) == .text("cloud text"))
    #expect(await cloud.count == 1)
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyNeverUploadsWithoutAllGuards() async {
    let cases: [(Bool, Bool, CloudCredentials?, Bool, Bool, TimeInterval)] = [
        (false, true, CloudCredentials(apiKey: "test", secretKey: "test"), true, false, 110),
        (true, false, CloudCredentials(apiKey: "test", secretKey: "test"), true, false, 110),
        (true, true, nil, true, false, 110),
        (true, true, CloudCredentials(apiKey: "test", secretKey: "test"), false, false, 110),
        (true, true, CloudCredentials(apiKey: "test", secretKey: "test"), true, true, 110),
        (true, true, CloudCredentials(apiKey: "test", secretKey: "test"), true, false, 100),
        (true, true, CloudCredentials(apiKey: "test", secretKey: "test"), true, false, 111)
    ]
    for (enabled, consent, keys, online, isWithdrawn, deadline) in cases {
        let withdrawn = Capture1252Withdrawal(); withdrawn.set(isWithdrawn)
        let (policy, cloud, _) = capture1252Policy(enabled: enabled, includesCaptures: consent,
                                                   keys: keys, online: online, withdrawn: withdrawn)
        let result = await policy.recognise(capture1252Request(deadline: deadline))
        #expect(await cloud.count == 0)
        #expect(result != .text("cloud text"))
    }
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyUsesSharedBaiduFailureClasses() async {
    let cases: [(TextRecognitionError, CaptureTextReplyOutcome)] = [
        (.cloudQuota, .failure(.quota)), (.cloudAuth, .failure(.auth)),
        (.cloudOffline, .failure(.offline)), (.cloudTimeout, .failure(.timeout)),
        (.cloudFailure, .failure(.failure)), (.cloudImageTooLarge, .failure(.failure)),
        (.recognitionFailed(domain: "fixture", code: 18), .failure(.failure))
    ]
    for (error, expected) in cases {
        let (policy, cloud, _) = capture1252Policy()
        await cloud.setError(error)
        #expect(await policy.recognise(capture1252Request()) == expected)
        #expect(await cloud.count == 1)
    }
}

private actor Capture1252SecondCheckPreferences: CloudRecognitionPreferencePort {
    private var reads = 0
    func isEnabled() async -> Bool { reads += 1; return reads == 1 }
    func setEnabled(_ enabled: Bool) async {}
    func consentRecord() async -> CloudRecognitionConsentRecord? {
        CloudRecognitionConsentRecord(granted: true, date: capture1252Now, includesCaptures: true)
    }
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async {}
}
private actor Capture1252WithdrawOnSecondKeyRead: CloudCredentialStore {
    private var reads = 0
    let flag: Capture1252Withdrawal
    init(flag: Capture1252Withdrawal) { self.flag = flag }
    func credentials() async -> CloudCredentials? {
        reads += 1
        if reads == 2 { flag.set(true) }
        return CloudCredentials(apiKey: "test", secretKey: "test")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyRechecksSwitchImmediatelyBeforeUpload() async {
    let cloud = Capture1252Cloud()
    let policy = CaptureCloudTextPolicy(preferences: Capture1252SecondCheckPreferences(),
        credentials: Capture1252Keys(CloudCredentials(apiKey: "test", secretKey: "test")),
        reachability: Capture1252Network(true), cloud: cloud, now: { capture1252Now },
        continuousTime: { 100 }, isWithdrawn: { _ in false })
    #expect(await policy.recognise(capture1252Request()) == .refused)
    #expect(await cloud.count == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyWithdrawalBetweenTakeAndSendMakesNoRequest() async {
    let flag = Capture1252Withdrawal()
    let cloud = Capture1252Cloud()
    let policy = CaptureCloudTextPolicy(preferences: Capture1252Preferences(enabled: true,
        record: CloudRecognitionConsentRecord(granted: true, date: capture1252Now, includesCaptures: true)),
        credentials: Capture1252WithdrawOnSecondKeyRead(flag: flag), reachability: Capture1252Network(true),
        cloud: cloud, now: { capture1252Now }, continuousTime: { 100 }, isWithdrawn: { _ in flag.get() })
    #expect(await policy.recognise(capture1252Request()) == nil)
    #expect(await cloud.count == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1252CapturePolicyDeclinedConsentNeverUploads() async {
    let cloud = Capture1252Cloud()
    let preferences = Capture1252Preferences(enabled: true,
        record: CloudRecognitionConsentRecord(granted: false, date: capture1252Now, includesCaptures: false))
    let policy = CaptureCloudTextPolicy(preferences: preferences,
        credentials: Capture1252Keys(CloudCredentials(apiKey: "test", secretKey: "test")),
        reachability: Capture1252Network(true), cloud: cloud, now: { capture1252Now },
        continuousTime: { 100 }, isWithdrawn: { _ in false })
    #expect(await policy.recognise(capture1252Request()) == .refused)
    #expect(await cloud.count == 0)
}
