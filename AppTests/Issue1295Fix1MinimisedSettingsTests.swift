import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1295 fix 1 (EXT-05, PREF-01): a minimised or hidden Settings window is still an open page. The answer given in
// the Capture notice meanwhile is on the row when the window comes back; only a closed page does no work, and a
// closed page shown again listens again.

private actor Preferences1295F1: CloudRecognitionPreferencePort {
    var enabled = true
    var record: CloudRecognitionConsentRecord? = .init(granted: true, date: Date(), includesCaptures: false)
    var answer: CaptureConsentAnswer = .notAsked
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

private actor Secrets1295F1: CloudSecretStorePort {
    var items: [String: String] = [:]
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { items[account] }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {
        items[account] = value
    }
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) { items[account] = nil }
}

private actor CoordinatorKeys1295F1: CloudCredentialStore {
    func credentials() async -> CloudCredentials? { .init(apiKey: "fixture", secretKey: "fixture") }
}

private final class Lease1295F1: CaptureTextNoticeLease, @unchecked Sendable { func end() {} }
private final class Notice1295F1: CaptureTextNoticePort, @unchecked Sendable {
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)? { Lease1295F1() }
    func noticeState(nonce: UUID) -> CaptureTextNoticeState? { nil }
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool { true }
    func noticeOwnerAlive() -> Bool { true }
    func clearNotice(nonce: UUID) {}
}

private actor BarOff1295F1: CaptureBarPreferencePort {
    func isCaptureBarEnabled() -> Bool { false }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

/// Declines the notice through the real coordinator and the App's change hook (helper refresh left out).
private func decline1295F1(_ preferences: Preferences1295F1) async {
    let created = Date()
    let coordinator = CaptureConsentCoordinator(preferences: preferences, credentials: CoordinatorKeys1295F1(),
        notice: Notice1295F1(), now: { created }, continuousTime: { 100 }, present: { _ in .decline },
        didChange: { await CaptureTextReceiver.consentDidChange(refreshAvailability: {}) },
        isWithdrawn: { _ in false })
    _ = await coordinator.prepare(CaptureTextRequest(createdAt: created, deadline: 105, png: Data([1])))
}

@MainActor private func find1295F1(_ id: String, in view: NSView?) -> NSView? {
    guard let view else { return nil }
    if view.accessibilityIdentifier() == id { return view }
    for child in view.subviews { if let found = find1295F1(id, in: child) { return found } }
    return nil
}

/// Settings open on 截图 and on screen, no keys; returns once the page's own reads (first one, 截图's) came back.
@MainActor private func panel1295F1() async throws -> (SettingsPanelWindow, Preferences1295F1, CloudRecognitionSettingsModel, NSView) {
    let preferences = Preferences1295F1()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
                                              keys: BaiduCloudCredentialStore(secrets: Secrets1295F1()))
    let display = InMemoryDisplayPreferencesStore()
    let panel = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: display), preferencesStore: display,
        defaults: UserDefaults(suiteName: "issue1295f1-\(UUID().uuidString)")!, capturePreferences: BarOff1295F1(),
        captureLocalize: { $0 },
        cloudRecognition: CloudRecognitionSettingsEnvironment(model: model, presentConsent: { _, _, answer in answer(false) }),
        openURL: { _ in })
    panel.window.orderFront(nil)
    panel.select(.capture)
    let row = try #require(find1295F1("settings.capture.ocr-capture-local", in: panel.window.contentView))
    try await waitUntil("page's reads came back") { await preferences.answerReads >= 2 }
    _ = await model.state()
    await MainActor.run {}
    #expect(row.isHidden)
    return (panel, preferences, model, row)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295Fix1AnswerWhileMinimisedIsOnTheRowWhenRestored() async throws {
    let (panel, preferences, _, row) = try await panel1295F1()
    defer { panel.window.close() }
    #expect(panel.window.styleMask.contains(.miniaturizable))
    panel.window.miniaturize(nil)
    try await waitUntil("window minimised") { panel.window.isMiniaturized }
    print("issue1295Fix1: window minimised in this host")
    #expect(!panel.window.isVisible)
    await decline1295F1(preferences)
    try await waitUntil("row follows the answer while minimised") { !row.isHidden }
    panel.window.deminiaturize(nil)
    try await waitUntil("window restored") { !panel.window.isMiniaturized && panel.window.isVisible }
    #expect(!row.isHidden)
}

/// ⌘H orders Mado's windows out without closing them; `orderOut` is that state for one window (hiding the test
/// host itself would hide every other test's windows).
@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295Fix1AnswerWhileHiddenIsOnTheRowWhenShownAgain() async throws {
    let (panel, preferences, _, row) = try await panel1295F1()
    defer { panel.window.close() }
    panel.window.orderOut(nil)
    #expect(!panel.window.isVisible)
    await decline1295F1(preferences)
    try await waitUntil("row follows the answer while hidden") { !row.isHidden }
    panel.window.orderFront(nil)
    #expect(!row.isHidden)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue1295Fix1ClosedPageShownAgainListensAgain() async throws {
    let (panel, preferences, model, row) = try await panel1295F1()
    defer { panel.window.close() }
    panel.window.close()
    // The page's read after closing cancels the Test (#1185).
    // Reads so far: the page's first two, the fixture's round trip, closing's and the round trip below.
    try await waitUntil("close read came back") { await preferences.answerReads >= 4 }
    _ = await model.state()
    await MainActor.run {}
    let before = await preferences.answerReads
    await decline1295F1(preferences)
    let afterAnswer = await preferences.answerReads
    _ = await model.state()
    await MainActor.run {}
    // Closed: the signal made the page read nothing (the coordinator's own two reads and this test's one only).
    #expect(await preferences.answerReads == afterAnswer + 1)
    #expect(afterAnswer - before == 2)
    #expect(row.isHidden)
    // Shown again as the App does: the page reads everything and shows the row.
    panel.show()
    try await waitUntil("reopened page reads the answer") { !row.isHidden }
    // Shown again, then hidden (⌘H): it listens again.
    panel.window.orderOut(nil)
    await preferences.setCaptureConsentAnswer(.included)
    await CaptureTextReceiver.consentDidChange(refreshAvailability: {})
    try await waitUntil("reopened page follows the next answer while hidden") { row.isHidden }
}
