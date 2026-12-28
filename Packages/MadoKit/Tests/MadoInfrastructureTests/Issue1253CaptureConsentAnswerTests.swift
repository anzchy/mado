import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

private actor CountedCloud1253: CloudTextRecognitionProviding {
    private var calls = 0
    func count() -> Int { calls }
    func recognise(_ image: Data, credentials: CloudCredentials) async throws(TextRecognitionError) -> String {
        calls += 1
        return "cloud"
    }
}

private actor Keys1253: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fixture", secretKey: "fixture") }
}

private actor Online1253: NetworkReachabilityPort {
    func isOnline() async -> Bool { true }
}

@Test(.timeLimit(.minutes(2))) func issue1253Fix1OwnedAnswerNeverRollsBackLaterSettingsWrite() async throws {
    for later in [CaptureConsentAnswer.included, .declined] {
        let suite = "capture-owned-answer-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
        let owner = UUID()
        await preferences.setCaptureConsentAnswer(.included, ownedBy: owner)
        #expect(await preferences.captureConsentAnswer() == .included)
        await preferences.setCaptureConsentAnswer(later)
        #expect(!(await preferences.restoreCaptureConsentAnswer(ifOwnedBy: owner)))
        #expect(await preferences.captureConsentAnswer() == later)
        let secondOwner = UUID()
        await preferences.setCaptureConsentAnswer(.declined, ownedBy: secondOwner)
        #expect(await preferences.restoreCaptureConsentAnswer(ifOwnedBy: secondOwner))
        #expect(await preferences.captureConsentAnswer() == .notAsked)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1253CaptureAnswerKeepsViewerConsentAndSurvivesSwitchAndKeyRemoval() async throws {
    let suite = "capture-answer-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    let original = CloudRecognitionConsentRecord(granted: true, date: Date(timeIntervalSince1970: 1_800_000_000))
    await preferences.setConsentRecord(original)
    #expect(await preferences.captureConsentAnswer() == .notAsked)
    await preferences.setCaptureConsentAnswer(.declined)
    #expect(await preferences.captureConsentAnswer() == .declined)
    defaults.set("unknown", forKey: "cloudRecognition.captureAnswer.v1")
    #expect(await preferences.captureConsentAnswer() == .notAsked)
    await preferences.setCaptureConsentAnswer(.declined)
    #expect(await preferences.consentRecord() == original)
    await preferences.setEnabled(false)
    #expect(await preferences.captureConsentAnswer() == .declined)
    await preferences.setCaptureConsentAnswer(.included)
    #expect(await preferences.captureConsentAnswer() == .included)
    #expect(await preferences.consentRecord() == original)
}

@Test(.timeLimit(.minutes(2))) func issue1253OldViewerConsentIsNotCaptureConsent() async throws {
    let suite = "capture-old-answer-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "cloudRecognition.consentGranted.v1")
    defaults.set(Date(timeIntervalSince1970: 1_800_000_000), forKey: "cloudRecognition.consentDate.v1")
    defaults.set(false, forKey: "cloudRecognition.consentCaptures.v1")
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    #expect(await preferences.captureConsentAnswer() == .notAsked)
    await preferences.setConsentRecord(.init(granted: true, date: Date(), includesCaptures: true))
    #expect(await preferences.captureConsentAnswer() == .included)
}

@Test(.timeLimit(.minutes(2))) func issue1253CaptureDeclinePreventsNetworkEvenWithOldIncludedRecord() async throws {
    let suite = "capture-decline-guard-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    await preferences.setEnabled(true)
    await preferences.setConsentRecord(.init(granted: true, date: Date(), includesCaptures: true))
    await preferences.setCaptureConsentAnswer(.declined)
    let cloud = CountedCloud1253()
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = CaptureCloudTextPolicy(preferences: preferences, credentials: Keys1253(),
        reachability: Online1253(), cloud: cloud, now: { instant }, continuousTime: { 100 },
        isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: instant, deadline: 110, png: Data([1]))
    #expect(await policy.recognise(request) == .refused)
    #expect(await cloud.count() == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1253LaterCaptureAgreementAllowsOldViewerRecord() async throws {
    let suite = "capture-later-agree-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    let viewer = CloudRecognitionConsentRecord(granted: true, date: Date(timeIntervalSince1970: 1_700_000_000))
    await preferences.setEnabled(true)
    await preferences.setConsentRecord(viewer)
    await preferences.setCaptureConsentAnswer(.included)
    let cloud = CountedCloud1253()
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = CaptureCloudTextPolicy(preferences: preferences, credentials: Keys1253(),
        reachability: Online1253(), cloud: cloud, now: { instant }, continuousTime: { 100 },
        isWithdrawn: { _ in false })
    let request = CaptureTextRequest(createdAt: instant, deadline: 110, png: Data([1]))
    #expect(await policy.recognise(request) == .text("cloud"))
    #expect(await cloud.count() == 1)
    #expect(await preferences.consentRecord() == viewer)
}
