import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1185 (spec #1183, state 35 `scroll=ocr` cases saved, testing, ok, unknown, cloudoff and the no-keys default):
// the Baidu Test on the 文字识别 group. D1–D6 are the brief's design-derived assertions.

private actor Secrets1185: CloudSecretStorePort {
    var items: [String: String] = [:]
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { items[account] }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {
        items[account] = value
    }
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) { items[account] = nil }
}

private actor Preferences1185: CloudRecognitionPreferencePort {
    var enabled = false
    var record: CloudRecognitionConsentRecord?
    /// With `holdReads`, each switch read waits for `releaseReads()`: the view's state read after a Test ends.
    private var holdReads = false
    private var heldReads: [CheckedContinuation<Void, Never>] = []
    func isEnabled() async -> Bool {
        if holdReads { await withCheckedContinuation { heldReads.append($0) } }
        return enabled
    }
    func setEnabled(_ enabled: Bool) async { self.enabled = enabled }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async { self.record = record }
    func hold() { holdReads = true }
    var held: Int { heldReads.count }
    func releaseReads() { holdReads = false; heldReads.forEach { $0.resume() }; heldReads = [] }
}

/// Stands in for Baidu: records each call; with `hold`, a call waits for `release()`.
private actor Runner1185: BaiduRecognitionTestRunning {
    private(set) var calls = 0
    /// Runs that were cancelled when they would have asked Baidu.
    private(set) var cancelled = 0
    var result: BaiduRecognitionTestResult = .passed
    var hold = false
    /// Hold only the first call (a rapid restart's second Test answers at once).
    var holdFirstOnly = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func runTest(credentials: CloudCredentials) async -> BaiduRecognitionTestResult {
        calls += 1
        if hold && (!holdFirstOnly || calls == 1) { await withCheckedContinuation { waiting.append($0) } }
        if Task.isCancelled {
            cancelled += 1
            return .cancelled
        }
        return result
    }
    func set(_ result: BaiduRecognitionTestResult, hold: Bool = false, firstOnly: Bool = false) {
        self.result = result; self.hold = hold; holdFirstOnly = firstOnly
    }
    func release() { waiting.forEach { $0.resume() }; waiting = [] }
}

private actor BarOff1185: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

@MainActor private struct Fixture1185 {
    let panel: SettingsPanelWindow
    let model: CloudRecognitionSettingsModel
    let runner: Runner1185
    let preferences: Preferences1185
    let locale: String

    func view<T: NSView>(_ id: String, as type: T.Type = NSView.self) throws -> T {
        func find(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return try #require(panel.window.contentView.flatMap(find) as? T, "\(id)")
    }
    var test: NSButton { get throws { try view("settings.capture.ocr-test", as: NSButton.self) } }
    var remove: NSButton { get throws { try view("settings.capture.ocr-remove", as: NSButton.self) } }
    var status: NSTextField { get throws { try view("settings.capture.ocr-test-status", as: NSTextField.self) } }
    var spinner: NSProgressIndicator { get throws { try view("settings.capture.ocr-test-spinner", as: NSProgressIndicator.self) } }
    var group: NSView { get throws { try view("settings.capture.ocr") } }
    func click(_ id: String) throws {
        let control = try view(id, as: NSControl.self)
        control.sendAction(control.action, to: control.target)
    }
    /// The shown result line, "" when none is shown.
    var line: String { get throws { try status.isHidden ? "" : status.stringValue } }
    func zh(_ zh: String, _ en: String) -> String { locale == "en" ? en : zh }
}

/// `keys`: saved before the window opens; `on`: consent given and the switch on.
/// `consent`: the consent alert's answer (nil: the alert is never answered).
@MainActor private func fixture1185(_ locale: String, keys: Bool = true, on: Bool = true,
                                    consent: Bool? = nil) async throws -> Fixture1185 {
    let catalog = locale == "en" ? [:] : try captureCatalog(locale)
    let preferences = Preferences1185()
    let runner = Runner1185()
    let model = CloudRecognitionSettingsModel(preferences: preferences, keys: BaiduCloudCredentialStore(secrets: Secrets1185()),
                                              testRunner: runner)
    if keys { try await model.saveKeys(apiKey: "AKAKAKAKWWMW", secretKey: "SK-secret") }
    if keys && on { #expect(await model.answerConsent(granted: true) == .enabled) }
    let display = InMemoryDisplayPreferencesStore()
    let panel = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
        defaults: UserDefaults(suiteName: "issue1185-\(UUID().uuidString)")!, capturePreferences: BarOff1185(),
        captureLocalize: { catalog[$0] ?? $0 },
        cloudRecognition: CloudRecognitionSettingsEnvironment(model: model, presentConsent: { _, _, answer in
            if let consent { answer(consent) }
        }),
        openURL: { _ in })
    panel.select(.capture)
    let f = Fixture1185(panel: panel, model: model, runner: runner, preferences: preferences, locale: locale)
    let saved = try f.view("settings.capture.ocr-saved-keys", as: NSTextField.self)
    let pill = try f.view("settings.capture.ocr-pill", as: NSTextField.self)
    try await waitUntil { keys ? !saved.isHidden : !pill.isHidden }
    return f
}

/// Runtime fit with the shared margin: a single-line button title, and a wrapping label in at most two lines.
@MainActor private func expectButtonFits(_ button: NSButton, _ test: String, _ locale: String) {
    let font = button.font ?? DesignMetrics.font("uiSmall")
    let textWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
    let measure = layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width, textWidth: textWidth,
                                      frame: button.frame.size)
    if !measure.fits { recordLayoutFailure(test: test, view: button, shown: button.title, locale: locale, measure: measure) }
    #expect(measure.fits, "\(locale) \(button.title): \(measure)")
}

@MainActor private func expectLabelFits(_ label: NSTextField, _ test: String, _ locale: String, maxLines: CGFloat = 2) {
    let font = label.font ?? DesignMetrics.font("uiSmall")
    let measure = layoutLabelMeasure(label.stringValue, font: font, frame: label.frame.size)
    if !measure.fits { recordLayoutFailure(test: test, view: label, shown: label.stringValue, locale: locale, measure: measure) }
    #expect(measure.fits, "\(locale) \(label.stringValue): \(measure)")
    let lineHeight = ("X" as NSString).boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                    attributes: [.font: font]).height.rounded(.up)
    #expect(label.frame.height <= maxLines * lineHeight + 1, "\(locale) \(label.stringValue): \(label.frame.height) pt")
}

@MainActor private func expectInsideGroup(_ views: [NSView], _ group: NSView) {
    for view in views where !view.isHidden {
        #expect(view.frame.minX >= 0 && view.frame.maxX <= group.frame.width + 0.5, "\(view.accessibilityIdentifier()) \(view.frame)")
        #expect(view.frame.minY >= 0 && view.frame.maxY <= group.frame.height + 0.5, "\(view.accessibilityIdentifier()) \(view.frame)")
    }
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"])
func issue1185D1TestSitsLeftOfRemoveOnTheSavedKeysRow(_ locale: String) async throws {
    let f = try await fixture1185(locale)
    defer { f.panel.window.close() }
    let test = try f.test, remove = try f.remove
    let saved = try f.view("settings.capture.ocr-saved-keys", as: NSTextField.self)
    #expect(!test.isHidden && test.isEnabled)
    #expect(test.title == f.zh("测试", "Test"))
    #expect(test.accessibilityLabel() == test.title)
    #expect(test.frame.maxX < remove.frame.minX, "\(test.frame) \(remove.frame)")
    #expect(abs(test.frame.midY - remove.frame.midY) <= 2)
    #expect(!test.frame.intersects(saved.frame) && !test.frame.intersects(remove.frame))
    // Before any Test there is no result line and no hint.
    #expect(try f.line.isEmpty)
    #expect(try f.view("settings.capture.ocr-test-hint").isHidden)
    expectButtonFits(test, "issue1185D1", locale)
    expectButtonFits(remove, "issue1185D1", locale)
    expectInsideGroup([test, remove, saved], try f.group)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"])
func issue1185D2WithoutKeysTestIsDisabledWithTheHint(_ locale: String) async throws {
    let f = try await fixture1185(locale, keys: false)
    defer { f.panel.window.close() }
    let test = try f.test
    let hint = try f.view("settings.capture.ocr-test-hint", as: NSTextField.self)
    let keysHint = try f.view("settings.capture.ocr-keys-hint", as: NSTextField.self)
    #expect(!test.isHidden && !test.isEnabled)
    #expect(test.title == f.zh("测试", "Test"))
    #expect(!hint.isHidden)
    #expect(hint.stringValue == f.zh("填写并保存 API Key 和 Secret Key 后可测试。", "Save the API Key and Secret Key to test."))
    #expect(hint.frame.minY >= keysHint.frame.maxY)
    for id in ["settings.capture.ocr-api-key", "settings.capture.ocr-secret-key", "settings.capture.ocr-save"] {
        #expect(!test.frame.intersects(try f.view(id).frame), "\(id)")
    }
    #expect(try f.line.isEmpty)
    expectButtonFits(test, "issue1185D2", locale)
    expectLabelFits(hint, "issue1185D2", locale)
    expectInsideGroup([test, hint], try f.group)
    // A click on the disabled button sends nothing.
    try f.click("settings.capture.ocr-test")
    try await Task.sleep(for: .milliseconds(50))
    #expect(await f.runner.calls == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"])
func issue1185D3RunningShowsCancelAndCancelShowsNoResult(_ locale: String) async throws {
    let f = try await fixture1185(locale)
    defer { f.panel.window.close() }
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 1 }
    let test = try f.test, spinner = try f.spinner, status = try f.status
    #expect(test.title == f.zh("取消", "Cancel") && test.isEnabled)
    #expect(!spinner.isHidden)
    #expect(spinner.accessibilityLabel() == f.zh("正在测试…", "Testing…"))
    #expect(try f.line == f.zh("正在测试…", "Testing…"))
    #expect(spinner.frame.maxX <= status.frame.minX && !spinner.frame.intersects(test.frame))
    expectButtonFits(test, "issue1185D3", locale)
    expectLabelFits(status, "issue1185D3", locale)
    // Cancel: back to Test, and no result line at all.
    try f.click("settings.capture.ocr-test")
    try await waitUntil { (try? f.test.title) == f.zh("测试", "Test") }
    await f.runner.release()
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty && spinner.isHidden)
    #expect(await f.model.state().test == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: [
    ("zh-Hans", "ok"), ("zh-Hans", "unknown"), ("zh-Hans", "cloudoff"),
    ("en", "ok"), ("en", "unknown"), ("en", "cloudoff"),
])
func issue1185D4D5ResultLineShowsTheSpecCopyBelowTheKeysRow(_ locale: String, _ testCase: String) async throws {
    let f = try await fixture1185(locale, on: testCase != "cloudoff")
    defer { f.panel.window.close() }
    await f.runner.set(testCase == "ok" ? .passed : .other)
    try f.click("settings.capture.ocr-test")
    let expected = switch testCase {
    case "ok": f.zh("✓ 测试成功，百度已返回文字识别结果。", "✓ Test passed: Baidu returned a text recognition result.")
    case "unknown": f.zh("⚠ 测试未通过。", "⚠ Test failed.")
    default: f.zh("⚠ 云识别已关闭，没有发送。", "⚠ Cloud Recognition is off. Nothing was sent.")
    }
    try await waitUntil { (try? f.line) == expected }
    #expect(await f.runner.calls == (testCase == "cloudoff" ? 0 : 1))
    let status = try f.status, test = try f.test, remove = try f.remove
    #expect(test.title == f.zh("测试", "Test"))
    #expect(try f.spinner.isHidden)
    #expect(status.accessibilityLabel() == expected)
    // D4: below the keys row (Test and 移除访问密钥) and below the keychain note.
    let keysHint = try f.view("settings.capture.ocr-keys-hint")
    #expect(status.frame.minY >= max(test.frame.maxY, remove.frame.maxY, keysHint.frame.maxY))
    let fallback = try f.view("settings.capture.ocr-fallback-hint")
    #expect(fallback.frame.minY >= status.frame.maxY)
    expectLabelFits(status, "issue1185D5-\(testCase)", locale)
    expectInsideGroup([status, fallback], try f.group)
    // D5: ✓/⚠ are drawn by the view; the localised strings do not carry them.
    if locale != "en" {
        let catalog = try captureCatalog(locale)
        for key in ["Test passed: Baidu returned a text recognition result.", "Test failed.",
                    "Cloud Recognition is off. Nothing was sent.", "Save the API Key and Secret Key to test."] {
            let value = try #require(catalog[key], "\(key)")
            #expect(!value.contains("✓") && !value.contains("⚠"))
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1185KeyAndSwitchChangesCancelAndClearTheResult() async throws {
    let f = try await fixture1185("zh-Hans")
    defer { f.panel.window.close() }
    // During a Test: turning the switch off cancels it; nothing is shown, then or when Baidu answers.
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 1 }
    let toggle = try f.view("settings.capture.ocr-cloud", as: NSSwitch.self)
    toggle.state = .off
    toggle.sendAction(toggle.action, to: toggle.target)
    try await waitUntil { await f.preferences.enabled == false }
    try await waitUntil { (try? f.test.title) == "测试" }
    await f.runner.release()
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    // After a Test: removing the keys clears its result.
    await f.runner.set(.passed)
    #expect(await f.model.answerConsent(granted: true) == .enabled)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { (try? f.line) == "✓ 测试成功，百度已返回文字识别结果。" }
    try f.click("settings.capture.ocr-remove")
    try await waitUntil { (try? f.view("settings.capture.ocr-pill").isHidden) == false }
    #expect(try f.line.isEmpty)
    #expect(await f.model.state().test == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1185ClosingSettingsCancelsTheTestAndClearsTheResult() async throws {
    let f = try await fixture1185("zh-Hans")
    // After a Test: closing and reopening Settings shows no result.
    try f.click("settings.capture.ocr-test")
    try await waitUntil { (try? f.line) == "✓ 测试成功，百度已返回文字识别结果。" }
    f.panel.window.close()
    try await waitUntil { await f.model.state().test == nil }
    // Reopened as the App does (the window is kept; a closed window posts no second willClose until shown again).
    f.panel.window.orderFront(nil)
    f.panel.select(.capture)
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    // During a Test: closing cancels it; Baidu's late answer is not shown.
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 2 }
    f.panel.window.close()
    try await waitUntil { (try? f.test.title) == "测试" }
    await f.runner.release()
    try await Task.sleep(for: .milliseconds(50))
    f.panel.select(.capture)
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    #expect(await f.model.state().test == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: [true, false])
func issue1185D6KeyViewLoopRunsKeysThenTestThenRemove(_ keys: Bool) async throws {
    let f = try await fixture1185("zh-Hans", keys: keys)
    defer { f.panel.window.close() }
    let service = try f.view("settings.capture.ocr-service")
    let apiKey = try f.view("settings.capture.ocr-api-key"), secretKey = try f.view("settings.capture.ocr-secret-key")
    let save = try f.view("settings.capture.ocr-save"), test = try f.test, remove = try f.remove
    // Saved: the fields and 保存 are hidden and skipped, so the next view after the service is Test.
    #expect(service.nextKeyView === apiKey)
    #expect(apiKey.nextKeyView === secretKey)
    #expect(secretKey.nextKeyView === save)
    #expect(save.nextKeyView === test)
    #expect(test.nextKeyView === remove)
    #expect(remove.nextKeyView != nil)
    #expect(![apiKey, secretKey, save, test, remove, service].contains { $0 === remove.nextKeyView })
}

// MARK: - Fix round 1 (oM1, gM2, oL4, gM3): ordering against cancel, close and restart

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["cancel", "close"])
func issue1185StoppingARetestNeverShowsTheEarlierResult(_ stop: String) async throws {
    // oM1: Test → ✓, Test again, then 取消 (or close Settings): the earlier ✓ must not come back, not even briefly.
    let f = try await fixture1185("zh-Hans")
    defer { f.panel.window.close() }
    try f.click("settings.capture.ocr-test")
    try await waitUntil { (try? f.line) == "✓ 测试成功，百度已返回文字识别结果。" }
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 2 }
    #expect(try f.line == "正在测试…")
    if stop == "cancel" { try f.click("settings.capture.ocr-test") } else { f.panel.window.close() }
    // Checked in the same main-actor turn as the click, before any model answer could arrive.
    #expect(try f.line.isEmpty)
    #expect(try f.test.title == "测试")
    await f.runner.release()
    try await waitUntil { await f.model.state().test == nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    #expect(await f.runner.cancelled == 1)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1185AFinishedTestShowsTestAndItsResultAtOnce() async throws {
    // oL4: the moment the Test ends the button reads 测试 again with the result, without waiting for another read of
    // the settings; so a click never meets a 取消 that would start a Test instead.
    let f = try await fixture1185("zh-Hans")
    defer { f.panel.window.close() }
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 1 }
    await f.preferences.hold()
    await f.runner.release()
    try await waitUntil { await f.preferences.held >= 1 }
    #expect(try f.test.title == "测试")
    #expect(try f.line == "✓ 测试成功，百度已返回文字识别结果。")
    #expect(try f.spinner.isHidden)
    await f.preferences.releaseReads()
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line == "✓ 测试成功，百度已返回文字识别结果。")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1185CancelThenTestAtOnceShowsTheNewTestsResult() async throws {
    // gM2: 取消 then 测试 with no pause; the cancel must not clear the Test started after it.
    let f = try await fixture1185("zh-Hans")
    defer { f.panel.window.close() }
    await f.runner.set(.passed, hold: true, firstOnly: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 1 }
    try f.click("settings.capture.ocr-test")
    try f.click("settings.capture.ocr-test")
    #expect(try f.test.title == "取消")
    await f.runner.release()
    try await waitUntil { (try? f.line) == "✓ 测试成功，百度已返回文字识别结果。" }
    #expect(await f.runner.calls == 2)
    #expect(await f.runner.cancelled == 1)
    #expect(try f.test.title == "测试")
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line == "✓ 测试成功，百度已返回文字识别结果。")
    #expect(await f.model.state().test == .passed)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1185DoubleClickStartsAndCancels() async throws {
    // gM3: two clicks in a row: the second reads 取消 and cancels; nothing is shown and no Test keeps running.
    let f = try await fixture1185("zh-Hans")
    defer { f.panel.window.close() }
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try f.click("settings.capture.ocr-test")
    #expect(try f.test.title == "测试")
    #expect(try f.line.isEmpty)
    try await Task.sleep(for: .milliseconds(50))
    await f.runner.release()
    try await waitUntil { await f.model.state().test == nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    #expect(try f.test.title == "测试")
    #expect(await f.runner.calls - f.runner.cancelled == 0)
}

/// gM3: what can change from outside the Test button while a Test runs.
enum Issue1185UIChange: String, CaseIterable, CustomTestStringConvertible {
    case saveKeys, removeKeys, consentAlert
    var testDescription: String { rawValue }
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: Issue1185UIChange.allCases)
func issue1185ChangesDuringATestLeaveNoResult(_ change: Issue1185UIChange) async throws {
    let f = try await fixture1185("zh-Hans", consent: true)
    defer { f.panel.window.close() }
    await f.runner.set(.passed, hold: true)
    try f.click("settings.capture.ocr-test")
    try await waitUntil { await f.runner.calls == 1 }
    switch change {
    case .saveKeys:
        // New keys saved while the old pair is being tested (the model's save, as the keys row would call it).
        try await f.model.saveKeys(apiKey: "AKNEWNEWNEW1", secretKey: "SK-new")
    case .removeKeys:
        try f.click("settings.capture.ocr-remove")
        try await waitUntil { (try? f.view("settings.capture.ocr-pill").isHidden) == false }
    case .consentAlert:
        // Consent withdrawn, then the switch turned on again: the consent alert is answered yes mid-Test.
        _ = await f.model.answerConsent(granted: false)
        let toggle = try f.view("settings.capture.ocr-cloud", as: NSSwitch.self)
        toggle.state = .on
        toggle.sendAction(toggle.action, to: toggle.target)
        try await waitUntil { await f.model.state().isOn }
    }
    await f.runner.release()
    try await waitUntil { (try? f.test.title) == "测试" }
    try await Task.sleep(for: .milliseconds(50))
    #expect(try f.line.isEmpty)
    #expect(await f.runner.cancelled == 1)
    #expect(await f.model.state().test == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: [true, false])
func issue1185DisabledTestIsExemptOnlyWithoutKeys(_ keys: Bool) async throws {
    // oM3: the "may be disabled" list excuses a disabled Test only while its no-keys hint shows.
    let f = try await fixture1185("zh-Hans", keys: keys)
    defer { f.panel.window.close() }
    let test = try f.test
    #expect(test.isEnabled == keys)
    let wasEnabled = test.isEnabled
    test.isEnabled = false
    defer { test.isEnabled = wasEnabled }
    let unexpected = CaptureDeferredSettingsControls.unexpectedDisabledIDs([test])
    #expect(unexpected == (keys ? ["settings.capture.ocr-test"] : []))
}
