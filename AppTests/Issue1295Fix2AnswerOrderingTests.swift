import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

private actor Preferences1295F2: CloudRecognitionPreferencePort {
    var enabled = true
    var record: CloudRecognitionConsentRecord? = .init(granted: true, date: Date(), includesCaptures: false)
    var answer: CaptureConsentAnswer = .notAsked
    private(set) var reads = 0
    private var hold = false
    private var parked: CheckedContinuation<Void, Never>?
    private var owner: UUID?
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ value: Bool) async { enabled = value }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ value: CloudRecognitionConsentRecord) async { record = value }
    func captureConsentAnswer() async -> CaptureConsentAnswer {
        let captured = answer
        reads += 1
        if hold {
            hold = false
            await withCheckedContinuation { parked = $0 }
        }
        return captured
    }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer) async { answer = value; owner = nil }
    func setCaptureConsentAnswer(_ value: CaptureConsentAnswer, ownedBy token: UUID) async {
        answer = value; owner = token
    }
    func restoreCaptureConsentAnswer(ifOwnedBy token: UUID) async -> Bool {
        guard owner == token else { return false }
        answer = .notAsked; owner = nil
        return true
    }
    func holdNext() { hold = true }
    var isParked: Bool { parked != nil }
    func release() { parked?.resume(); parked = nil }
}

private actor Secrets1295F2: CloudSecretStorePort {
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { nil }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {}
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) {}
}

private actor BarOff1295F2: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

@MainActor private func find1295F2(_ id: String, in view: NSView?) -> NSView? {
    guard let view else { return nil }
    if view.accessibilityIdentifier() == id { return view }
    for child in view.subviews { if let found = find1295F2(id, in: child) { return found } }
    return nil
}

@MainActor private struct Fixture1295F2 {
    let panel: SettingsPanelWindow
    let preferences: Preferences1295F2
    let model: CloudRecognitionSettingsModel
    let group: CloudRecognitionSettingsGroup
    let row: NSView
    let allow: NSButton
}

@MainActor private func fixture1295F2() async throws -> Fixture1295F2 {
    let preferences = Preferences1295F2()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
        keys: BaiduCloudCredentialStore(secrets: Secrets1295F2()))
    let display = InMemoryDisplayPreferencesStore()
    let panel = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
        defaults: UserDefaults(suiteName: "issue1295f2-\(UUID().uuidString)")!, capturePreferences: BarOff1295F2(),
        captureLocalize: { $0 },
        cloudRecognition: CloudRecognitionSettingsEnvironment(model: model, presentConsent: { _, _, answer in answer(true) }),
        openURL: { _ in })
    panel.window.orderFront(nil)
    panel.select(.capture)
    let group = try #require(find1295F2("settings.capture.ocr", in: panel.window.contentView) as? CloudRecognitionSettingsGroup)
    let row = try #require(find1295F2("settings.capture.ocr-capture-local", in: group))
    let allow = try #require(find1295F2("settings.capture.ocr-capture-allow", in: group) as? NSButton)
    try await waitUntil("initial page reads") { await preferences.reads >= 2 }
    _ = await model.state()
    await MainActor.run {}
    #expect(row.isHidden)
    return Fixture1295F2(panel: panel, preferences: preferences, model: model, group: group, row: row, allow: allow)
}

@MainActor private func change1295F2(_ answer: CaptureConsentAnswer, in f: Fixture1295F2) async {
    await f.preferences.setCaptureConsentAnswer(answer)
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: [CaptureConsentAnswer.declined, .included])
func issue1295Fix2OldFullReadCannotOverwriteAnswer(_ answer: CaptureConsentAnswer) async throws {
    let f = try await fixture1295F2()
    defer { f.panel.window.close() }
    if answer == .included { await change1295F2(.declined, in: f); try await waitUntil("declined row") { !f.row.isHidden } }
    await f.preferences.holdNext()
    f.group.refresh()
    try await waitUntil("old full read held") { await f.preferences.isParked }
    await change1295F2(answer, in: f)
    try await waitUntil("answer signal applied") { f.row.isHidden == (answer != .declined) }
    await f.preferences.release()
    _ = await f.model.state()
    await MainActor.run {}
    #expect(f.row.isHidden == (answer != .declined))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295Fix2AllowUploadOverlappingSignalKeepsStoredAnswer() async throws {
    let f = try await fixture1295F2()
    defer { f.panel.window.close() }
    await change1295F2(.declined, in: f)
    try await waitUntil("declined row") { !f.row.isHidden }
    let before = await f.preferences.reads
    await f.preferences.holdNext()
    f.allow.sendAction(f.allow.action, to: f.allow.target)
    try await waitUntil("allow final read held") { await f.preferences.isParked }
    await change1295F2(.declined, in: f)
    try await waitUntil("signal read") { await f.preferences.reads >= before + 2 }
    await f.preferences.release()
    _ = await f.model.state()
    await MainActor.run {}
    #expect(f.row.isHidden == (await f.preferences.answer != .declined))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295Fix2QuickAnswersAndRollbackFollowStore() async throws {
    let f = try await fixture1295F2()
    defer { f.panel.window.close() }
    await f.preferences.holdNext()
    await change1295F2(.declined, in: f)
    try await waitUntil("first signal held") { await f.preferences.isParked }
    await change1295F2(.included, in: f)
    try await waitUntil("second signal read") { await f.preferences.reads >= 5 }
    await f.preferences.release()
    #expect(f.row.isHidden)
    let token = UUID()
    await f.preferences.setCaptureConsentAnswer(.declined, ownedBy: token)
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
    try await waitUntil("owned answer visible") { !f.row.isHidden }
    #expect(await f.preferences.restoreCaptureConsentAnswer(ifOwnedBy: token))
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
    try await waitUntil("rollback visible") { f.row.isHidden }
    #expect(await f.preferences.answer == .notAsked)
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func issue1295Fix2CloseInvalidatesReadAndReopenListens(_ otherSection: Bool) async throws {
    let f = try await fixture1295F2()
    defer { f.panel.window.close() }
    var layouts = 0
    f.group.onHeightChange = { _ in layouts += 1 }
    await f.preferences.holdNext()
    await change1295F2(.declined, in: f)
    try await waitUntil("answer read held") { await f.preferences.isParked }
    let heldReads = await f.preferences.reads
    f.panel.window.close()
    let layoutsAtClose = layouts
    await f.preferences.release()
    try await waitUntil("close refresh settled") { await f.preferences.reads >= heldReads + 1 }
    _ = await f.model.state()
    await MainActor.run {}
    #expect(f.row.isHidden)
    #expect(layouts == layoutsAtClose)
    let before = await f.preferences.reads
    await change1295F2(.declined, in: f)
    _ = await f.model.state()
    await MainActor.run {}
    #expect(await f.preferences.reads == before + 1)
    if otherSection { f.panel.select(.general) }
    f.panel.show()
    if otherSection { f.panel.select(.capture) }
    try await waitUntil("reopened answer visible") { !f.row.isHidden }
    await change1295F2(.included, in: f)
    try await waitUntil("reopened listener updates") { f.row.isHidden }
}
