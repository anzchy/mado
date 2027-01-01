import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1295 (EXT-05, PREF-01): with Settings › 截图 open, the answer given in the Capture notice shows or removes the row
// 「截图识别文字只用本机识别」 and 「允许上传…」 at once, through the coordinator's change hook and nothing else.

/// The switch, consent and Capture answer in memory, with the coordinator's ownership rules (no Mac preference).
private actor Preferences1295: CloudRecognitionPreferencePort {
    var enabled = false
    var record: CloudRecognitionConsentRecord?
    var answer: CaptureConsentAnswer = .notAsked
    /// Every read of the Capture answer: the last read of each state the page asks for.
    private(set) var answerReads = 0
    private var owner: UUID?
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ value: Bool) async { enabled = value }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async { record = value }
    func captureConsentAnswer() async -> CaptureConsentAnswer { answerReads += 1; return answer }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value; owner = nil }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer, ownedBy token: UUID) async {
        answer = value; owner = token
    }
    func restoreCaptureConsentAnswer(ifOwnedBy token: UUID) async -> Bool {
        guard owner == token else { return false }
        answer = .notAsked; owner = nil
        return true
    }
}

/// Waits until the page's own reads of the model have all come back (`reads` of the answer, the last thing a state
/// read asks for), then goes once more through the same actors, so no read begun before the answer changes can land
/// after it.
@MainActor private func settle1295(_ preferences: Preferences1295, _ model: CloudRecognitionSettingsModel,
                                   reads: Int) async throws {
    try await waitUntil("page's reads came back") { await preferences.answerReads >= reads }
    _ = await model.state()
    await MainActor.run {}
}

/// Keychain stand-in; nothing reaches the macOS Keychain.
private actor Secrets1295: CloudSecretStorePort {
    var items: [String: String] = [:]
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { items[account] }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {
        items[account] = value
    }
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) { items[account] = nil }
}

/// The coordinator's keys: present, so the notice's answer is stored whatever the page shows.
private actor CoordinatorKeys1295: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fixture", secretKey: "fixture") }
}

/// Stands in for Baidu's Test; with `hold`, a run waits for `release()`.
private actor Runner1295: BaiduRecognitionTestRunning {
    private(set) var calls = 0
    var hold = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func runTest(credentials: CloudCredentials) async -> BaiduRecognitionTestResult {
        calls += 1
        if hold { await withCheckedContinuation { waiting.append($0) } }
        return .passed
    }
    func setHold(_ value: Bool) { hold = value }
    func release() { waiting.forEach { $0.resume() }; waiting = [] }
}

private final class Lease1295: CaptureTextNoticeLease, @unchecked Sendable { func end() {} }
private final class Notice1295: CaptureTextNoticePort, @unchecked Sendable {
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? { Lease1295() }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { nil }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { true }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) {}
}

private actor BarOff1295: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

/// Answers the notice with `choice` through the real coordinator, whose change hook is the App's (#1295); only the
/// helper's advisory refresh is left out, so no Mac preference is written.
private func answerNotice1295(_ choice: CaptureConsentChoice, preferences: Preferences1295) async -> CaptureConsentDecision {
    let created = Date()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: CoordinatorKeys1295(),
        notice: Notice1295(), now: { created }, continuousTime: { 100 },
        present: { _ in choice },
        didChange: { await CaptureTextReceiver.consentDidChange(refreshAvailability: {}) },
        isWithdrawn: { _ in false })
    return await coordinator.prepare(CaptureTextRequest(createdAt: created, deadline: 105, png: Data([1])))
}

@MainActor private final class Recorder1295 {
    var alert: NSAlert?
    var agree = true
    func present(_ alert: NSAlert, answer: @escaping @MainActor (Bool) -> Void) {
        self.alert = alert
        answer(agree)
    }
}

@MainActor private func find1295(_ id: String, in view: NSView?) -> NSView? {
    guard let view else { return nil }
    if view.accessibilityIdentifier() == id { return view }
    for child in view.subviews { if let found = find1295(id, in: child) { return found } }
    return nil
}

@MainActor private struct Fixture1295 {
    let panel: SettingsPanelWindow
    let preferences: Preferences1295
    let model: CloudRecognitionSettingsModel
    let runner: Runner1295
    let recorder: Recorder1295
    let locale: String
    func view<T: NSView>(_ id: String, as type: T.Type = NSView.self) throws -> T {
        try #require(find1295(id, in: panel.window.contentView) as? T, "\(id)")
    }
    var label: NSTextField { get throws { try view("settings.capture.ocr-capture-local", as: NSTextField.self) } }
    var allow: NSButton { get throws { try view("settings.capture.ocr-capture-allow", as: NSButton.self) } }
    var rowShown: Bool { (try? !label.isHidden && !allow.isHidden) ?? false }
    var rowHidden: Bool { (try? label.isHidden && allow.isHidden) ?? false }
    func zh(_ zh: String, _ en: String) -> String { locale == "en" ? en : zh }
}

/// Settings open on 截图, shown on screen as the App shows it. `keys`: saved, switch on and consent given.
@MainActor private func fixture1295(_ locale: String, keys: Bool = true) async throws -> Fixture1295 {
    let catalog = locale == "en" ? [:] : try captureCatalog(locale)
    let preferences = Preferences1295()
    let runner = Runner1295()
    let recorder = Recorder1295()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
                                              keys: BaiduCloudCredentialStore(secrets: Secrets1295()), testRunner: runner)
    if keys {
        try await model.saveKeys(apiKey: "AKAKAKAKWWMW", secretKey: "SK-secret")
        #expect(await model.answerConsent(granted: true) == .enabled)
    } else {
        await preferences.setEnabled(true)
        await preferences.setConsentRecord(.init(granted: true, date: Date(), includesCaptures: false))
    }
    let display = InMemoryDisplayPreferencesStore()
    let panel = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
        defaults: UserDefaults(suiteName: "issue1295-\(UUID().uuidString)")!, capturePreferences: BarOff1295(),
        captureLocalize: { catalog[$0] ?? $0 },
        cloudRecognition: CloudRecognitionSettingsEnvironment(model: model, presentConsent: { _, alert, answer in
            recorder.present(alert, answer: answer)
        }),
        openURL: { _ in })
    panel.window.orderFront(nil)
    panel.select(.capture)
    let f = Fixture1295(panel: panel, preferences: preferences, model: model, runner: runner, recorder: recorder,
                        locale: locale)
    let ready = try f.view(keys ? "settings.capture.ocr-saved-keys" : "settings.capture.ocr-pill", as: NSTextField.self)
    try await waitUntil("page read the model") { !ready.isHidden }
    // The group's first read and the one 截图 starts when selected.
    try await settle1295(preferences, model, reads: 2)
    #expect(f.rowHidden)
    return f
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: ["zh-Hans", "en"])
func issue1295DeclineInNoticeShowsRowOnOpenSectionAndAllowStillRemovesIt(_ locale: String) async throws {
    let f = try await fixture1295(locale)
    defer { f.panel.window.close() }
    guard case .refused = await answerNotice1295(.decline, preferences: f.preferences) else {
        Issue.record("declining must refuse the upload"); return
    }
    #expect(await f.preferences.answer == .declined)
    try await waitUntil("declined row appears on the open section") { f.rowShown }
    let label = try f.label, button = try f.allow
    #expect(label.stringValue == f.zh("截图识别文字只用本机识别", "Recognise Text in Captures uses on-device recognition only"))
    #expect(button.title == f.zh("允许上传…", "Allow Upload…"))
    // Same fit checks as #1253.
    expectLayoutFits(layoutLabelMeasure(label.stringValue, font: label.font!, frame: label.frame.size),
                     view: label, shown: label.stringValue, locale: locale, test: "issue1295Row")
    let textWidth = (button.title as NSString).size(withAttributes: [.font: button.font!]).width
    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                                        textWidth: textWidth, frame: button.frame.size),
                     view: button, shown: button.title, locale: locale, test: "issue1295Row")
    // The row joins the key view loop after 移除访问密钥.
    #expect(try f.view("settings.capture.ocr-remove").nextKeyView === button)
    // Agreeing from the declined answer through 允许上传… removes the row at once, as before.
    button.sendAction(button.action, to: button.target)
    try await waitUntil("agreeing hides the row") { f.rowHidden }
    #expect(f.recorder.alert?.messageText == f.zh("截图也用百度识别文字？", "Use Baidu for Captures too?"))
    #expect(await f.preferences.answer == .included)
    #expect(try f.view("settings.capture.ocr-remove").nextKeyView !== button)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295AgreeInNoticeKeepsRowHiddenOnOpenSection() async throws {
    let f = try await fixture1295("zh-Hans")
    defer { f.panel.window.close() }
    guard case .ready = await answerNotice1295(.agree, preferences: f.preferences) else {
        Issue.record("agreeing must let the upload go ahead"); return
    }
    #expect(await f.preferences.answer == .included)
    // The page read the new answer (the hook ran after the store) and still shows no row.
    let cloud = try f.view("settings.capture.ocr-cloud", as: NSSwitch.self)
    #expect(cloud.state == .on)
    #expect(f.rowHidden)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295AnswerKeepsTypedKeysFocusAndScroll() async throws {
    let f = try await fixture1295("zh-Hans", keys: false)
    defer { f.panel.window.close() }
    let api = try f.view("settings.capture.ocr-api-key", as: NSTextField.self)
    let secret = try f.view("settings.capture.ocr-secret-key", as: NSSecureTextField.self)
    api.stringValue = "typed-api"
    secret.stringValue = "typed-secret"
    #expect(f.panel.window.makeFirstResponder(api))
    let editor = try #require(f.panel.window.firstResponder as? NSTextView)
    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
    editor.insertText("-more", replacementRange: editor.selectedRange())
    let scroll = try #require(api.enclosingScrollView)
    let origin = scroll.contentView.bounds.origin
    _ = await answerNotice1295(.decline, preferences: f.preferences)
    try await waitUntil("declined row appears on the open section") { f.rowShown }
    #expect(api.stringValue == "typed-api-more")
    #expect(secret.stringValue == "typed-secret")
    #expect(!api.isHidden && !secret.isHidden)
    #expect(f.panel.window.firstResponder === editor && editor.delegate === api)
    #expect(scroll.contentView.bounds.origin == origin)
    #expect(await f.model.state().hasKeys == false)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295AnswerKeepsRunningTestAndItsResult() async throws {
    let f = try await fixture1295("zh-Hans")
    defer { f.panel.window.close() }
    let test = try f.view("settings.capture.ocr-test", as: NSButton.self)
    let status = try f.view("settings.capture.ocr-test-status", as: NSTextField.self)
    let spinner = try f.view("settings.capture.ocr-test-spinner", as: NSProgressIndicator.self)
    await f.runner.setHold(true)
    test.sendAction(test.action, to: test.target)
    try await waitUntil("Test is running") { await f.runner.calls == 1 }
    #expect(test.title == "取消")
    _ = await answerNotice1295(.decline, preferences: f.preferences)
    try await waitUntil("declined row appears on the open section") { f.rowShown }
    // The running Test carries on: 取消, spinner and 正在测试… stay.
    #expect(test.title == "取消")
    #expect(!spinner.isHidden)
    #expect(status.stringValue == "正在测试…")
    await f.runner.release()
    try await waitUntil("Test result shows") { !status.isHidden && status.stringValue.hasPrefix("✓ ") }
    // A later answer change leaves the result line as it is.
    await f.preferences.setCaptureConsentAnswer(.notAsked)
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
    try await waitUntil("row follows the new answer") { f.rowHidden }
    #expect(status.stringValue.hasPrefix("✓ ") && !status.isHidden)
    #expect(test.title == "测试")
    #expect(await f.runner.calls == 1)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295ClosedPageGetsNoWorkAndIsReleased() async throws {
    let preferences = Preferences1295()
    await preferences.setEnabled(true)
    await preferences.setConsentRecord(.init(granted: true, date: Date(), includesCaptures: false))
    let model = CloudRecognitionSettingsModel(preferences: preferences,
                                              keys: BaiduCloudCredentialStore(secrets: Secrets1295()))
    let environment = CloudRecognitionSettingsEnvironment(model: model, presentConsent: { _, _, answer in answer(false) })
    func page() -> (NSWindow, CloudRecognitionSettingsGroup) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let group = CloudRecognitionSettingsGroup(width: 528, labelWidth: 120, valueX: 136, environment: environment,
                                                  localize: { $0 }, openURL: { _ in })
        window.contentView?.addSubview(group)
        window.orderFront(nil)
        return (window, group)
    }
    var closedWindow: NSWindow?
    var closed: CloudRecognitionSettingsGroup?
    (closedWindow, closed) = page()
    weak var released = closed
    let (openWindow, open) = page()
    defer { openWindow.close() }
    let closedRow = try #require(find1295("settings.capture.ocr-capture-local", in: closed))
    let openRow = try #require(find1295("settings.capture.ocr-capture-local", in: open))
    closedWindow?.close()
    // Both pages' first reads, and the one closing starts after it cancels the Test (#1185), all before the answer.
    try await settle1295(preferences, model, reads: 3)
    #expect(closedRow.isHidden && openRow.isHidden)
    _ = await answerNotice1295(.decline, preferences: preferences)
    // The open page got the same signal and read the model; the closed one did nothing.
    try await waitUntil("open page shows the row") { !openRow.isHidden }
    _ = await model.state()
    _ = await model.state()
    #expect(closedRow.isHidden)
    // Closed and released: nothing keeps the page alive, and a later signal reaches nothing.
    closed?.removeFromSuperview()
    closed = nil
    closedWindow = nil
    try await waitUntil("closed page released") { released == nil }
    await preferences.setCaptureConsentAnswer(.included)
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
    try await waitUntil("open page hides the row") { openRow.isHidden }
}
