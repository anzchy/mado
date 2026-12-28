import Foundation
import Testing
import MadoApplication

private actor SettingsAnswer1253: CloudRecognitionPreferencePort {
    var enabled = false
    var viewer = CloudRecognitionConsentRecord(granted: true, date: Date(timeIntervalSince1970: 1_700_000_000))
    var answer: CaptureConsentAnswer = .declined
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ value: Bool) async { enabled = value }
    func consentRecord() async -> CloudRecognitionConsentRecord? { viewer }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async { viewer = value }
    func captureConsentAnswer() async -> CaptureConsentAnswer { answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value }
}
private actor EmptySecrets1253: CloudSecretStorePort {
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { nil }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {}
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) {}
}

@Test(.timeLimit(.minutes(2))) func issue1253SettingsShowsDeclineAndReallowsWithoutChangingViewer() async {
    let preferences = SettingsAnswer1253()
    let viewer = await preferences.consentRecord()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
        keys: BaiduCloudCredentialStore(secrets: EmptySecrets1253()))
    #expect(await model.state().captureAnswer == .declined)
    await model.allowCaptureUpload()
    #expect(await model.state().captureAnswer == .included)
    #expect(await preferences.consentRecord() == viewer)
    #expect(await preferences.isEnabled() == false)
}
