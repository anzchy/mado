import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test func issue1253CaptureAnswerKeepsViewerConsentAndSurvivesSwitchAndKeyRemoval() async throws {
    let suite = "capture-answer-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UserDefaultsCloudRecognitionPreferences(defaults: defaults)
    let original = CloudRecognitionConsentRecord(granted: true, date: Date(timeIntervalSince1970: 1_800_000_000))
    await preferences.setConsentRecord(original)
    #expect(await preferences.captureConsentAnswer() == .notAsked)
    await preferences.setCaptureConsentAnswer(.declined)
    #expect(await preferences.captureConsentAnswer() == .declined)
    #expect(await preferences.consentRecord() == original)
    await preferences.setEnabled(false)
    #expect(await preferences.captureConsentAnswer() == .declined)
    await preferences.setCaptureConsentAnswer(.included)
    #expect(await preferences.captureConsentAnswer() == .included)
    #expect(await preferences.consentRecord() == original)
}

@Test func issue1253OldViewerConsentIsNotCaptureConsent() async throws {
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
