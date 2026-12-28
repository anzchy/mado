import AppKit
import Testing
import MadoApplication

private actor RowPreferences1253: CloudRecognitionPreferencePort {
    var answer: CaptureConsentAnswer
    init(_ answer: CaptureConsentAnswer) { self.answer = answer }
    func isEnabled() async -> Bool { false }
    func setEnabled(_ value: Bool) async {}
    func consentRecord() async -> CloudRecognitionConsentRecord? { .init(granted: true, date: Date()) }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async {}
    func captureConsentAnswer() async -> CaptureConsentAnswer { answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value }
}
private actor RowSecrets1253: CloudSecretStorePort {
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { nil }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {}
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) {}
}
@MainActor private final class RowRecorder1253 {
    var alert: NSAlert?
    func present(_ alert: NSAlert, answer: @escaping @MainActor (Bool) -> Void) {
        self.alert = alert
        answer(true)
    }
}
@MainActor private func findRow1253(_ id: String, in view: NSView) -> NSView? {
    if view.accessibilityIdentifier() == id { return view }
    for child in view.subviews { if let found = findRow1253(id, in: child) { return found } }
    return nil
}

// Pinned page 35 76dc64b0b4162ade9451c1addc28b95a22955ca88612b17e282ff030e31890b8.
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue1253SettingsRowOnlyForDeclineFitsAndReanswers(_ locale: String) async throws {
    let catalog = try captureCatalog(locale)
    let localize: (String) -> String = { catalog[$0] ?? $0 }
    let preferences = RowPreferences1253(.declined)
    let recorder = RowRecorder1253()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
        keys: BaiduCloudCredentialStore(secrets: RowSecrets1253()))
    let environment = CloudRecognitionSettingsEnvironment(model: model,
        presentConsent: { _, alert, answer in recorder.present(alert, answer: answer) })
    let group = CloudRecognitionSettingsGroup(width: 528, labelWidth: 120, valueX: 136,
        environment: environment, localize: localize, openURL: { _ in })
    let label = try #require(findRow1253("settings.capture.ocr-capture-local", in: group) as? NSTextField)
    let button = try #require(findRow1253("settings.capture.ocr-capture-allow", in: group) as? NSButton)
    try await waitUntil("declined row appears") { !label.isHidden && !button.isHidden }
    #expect(label.stringValue == (locale == "en"
        ? "Recognise Text in Captures uses on-device recognition only" : "截图识别文字只用本机识别"))
    #expect(button.title == (locale == "en" ? "Allow Upload…" : "允许上传…"))
    expectLayoutFits(layoutLabelMeasure(label.stringValue, font: label.font!, frame: label.frame.size),
                     view: label, shown: label.stringValue, locale: locale, test: "issue1253SettingsRow")
    let textWidth = (button.title as NSString).size(withAttributes: [.font: button.font!]).width
    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                                        textWidth: textWidth, frame: button.frame.size),
                     view: button, shown: button.title, locale: locale, test: "issue1253SettingsRow")
    button.sendAction(button.action, to: button.target)
    try await waitUntil("answer hides declined row") { label.isHidden && button.isHidden }
    #expect(recorder.alert?.messageText == (locale == "en" ? "Use Baidu for Captures too?" : "截图也用百度识别文字？"))
    #expect(await preferences.captureConsentAnswer() == .included)
}
