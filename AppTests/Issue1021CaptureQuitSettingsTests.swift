import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1021 (device B1). WI-3: a helper started (at login, or by anyone) while the shared switch is off exits before any bar,
// hotkey or Screen Recording work. WI-4: Settings removes a login item left with the switch off whenever it reads the
// capture rows, and reads them again when the helper's Quit announces the switch went off, without a pane switch.

@MainActor private final class Lock: CaptureHelperInstanceLockPort {
    let result: CaptureHelperInstanceClaim
    init(_ result: CaptureHelperInstanceClaim) { self.result = result }
    func claim() -> CaptureHelperInstanceClaim { result }
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1021HelperStartedWithTheSwitchOffExitsWithoutABar() {
    for claim: CaptureHelperInstanceClaim in [.acquired, .unavailable] {
        var log: [String] = []
        CaptureHelperStartup.launch(lock: Lock(claim), barEnabled: { false }, exit: { log.append("exit") },
                                    start: { log.append("start") })
        #expect(log == ["exit"], "\(claim)")

        log = []
        CaptureHelperStartup.launch(lock: Lock(claim), barEnabled: { true }, exit: { log.append("exit") },
                                    start: { log.append("start") })
        #expect(log == ["start"], "\(claim)")
    }
    var log: [String] = []
    CaptureHelperStartup.launch(lock: Lock(.heldElsewhere), barEnabled: { true }, exit: { log.append("exit") },
                                start: { log.append("start") })
    #expect(log == ["exit"])
}

private actor Bar: CaptureBarPreferencePort {
    var enabled: Bool
    init(_ enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) { self.enabled = enabled }
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

private actor LoginItem: CaptureLoginItemPort {
    var current: CaptureLoginItemStatus
    var unregisters = 0
    var refusals: Int
    init(_ status: CaptureLoginItemStatus, refusals: Int = 0) {
        current = status
        self.refusals = refusals
    }
    func status() -> CaptureLoginItemStatus { current }
    func register() { current = .enabled }
    func unregister() throws {
        unregisters += 1
        if refusals > 0 {
            refusals -= 1
            throw NSError(domain: "issue1021", code: 22)
        }
        current = .notRegistered
    }
    func openLoginItemsSettings() {}
}

@MainActor private struct Fixture {
    let panel: SettingsPanelWindow
    let bar: Bar
    let login: LoginItem

    init(bar: Bar, login: LoginItem) {
        let preferences = InMemoryDisplayPreferencesStore()
        self.bar = bar
        self.login = login
        panel = SettingsPanelWindow(
            cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            appearanceAdapter: WindowAppearanceAdapter(preferencesStore: preferences),
            preferencesStore: preferences,
            defaults: UserDefaults(suiteName: "issue1021-\(UUID().uuidString)")!,
            capturePreferences: bar, captureLocalize: { $0 }, captureLoginItem: login,
            captureSignal: { _ in }, captureYieldActivation: { _ in })
        panel.select(.capture)
    }

    func view<T: NSView>(_ id: String, as: T.Type) throws -> T {
        func walk(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for child in view.subviews { if let found = walk(child) { return found } }
            return nil
        }
        return try #require(panel.window.contentView.flatMap(walk) as? T)
    }
}

/// Polls until `condition` holds or about two seconds pass.
@MainActor private func eventually(_ condition: () async -> Bool) async {
    for _ in 0..<200 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1021SettingsRemovesALoginItemLeftWithTheSwitchOff() async throws {
    let fixture = Fixture(bar: Bar(false), login: LoginItem(.enabled))
    defer { fixture.panel.window.close() }
    let toggle = try fixture.view("settings.capture.login", as: NSSwitch.self)
    let retry = try fixture.view("settings.capture.login-retry", as: NSButton.self)
    let hint = try fixture.view("settings.capture.login-hint", as: NSTextField.self)
    await eventually { await fixture.login.current == .notRegistered && toggle.state == .off }
    #expect(await fixture.login.current == .notRegistered)
    #expect(await fixture.login.unregisters >= 1)
    #expect(toggle.state == .off)
    #expect(retry.isHidden)
    #expect(hint.stringValue == "When on, the Capture Bar appears when you log in to your Mac.")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1021SettingsAsksNoRemovalWhenNothingIsRegistered() async throws {
    let fixture = Fixture(bar: Bar(false), login: LoginItem(.notRegistered))
    defer { fixture.panel.window.close() }
    let toggle = try fixture.view("settings.capture.login", as: NSSwitch.self)
    let retry = try fixture.view("settings.capture.login-retry", as: NSButton.self)
    let enabled = try fixture.view("settings.capture.enabled", as: NSSwitch.self)
    fixture.panel.show()
    await eventually { enabled.state == .off && !toggle.isEnabled }
    // Several reads (build, select, show): none asks for a removal.
    try? await Task.sleep(for: .milliseconds(200))
    #expect(await fixture.login.unregisters == 0)
    #expect(retry.isHidden)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1021SettingsKeepsTheRetryRowWhenTheRemovalIsRefused() async throws {
    let fixture = Fixture(bar: Bar(false), login: LoginItem(.enabled, refusals: 1_000))
    defer { fixture.panel.window.close() }
    let toggle = try fixture.view("settings.capture.login", as: NSSwitch.self)
    let retry = try fixture.view("settings.capture.login-retry", as: NSButton.self)
    await eventually { !retry.isHidden }
    #expect(!retry.isHidden)
    #expect(toggle.state == .on)
    #expect(await fixture.login.unregisters >= 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1021SettingsShowsTheQuitWithoutAPaneSwitch() async throws {
    // The bar and Start at Login on; Settings open on 截图 and showing them.
    let fixture = Fixture(bar: Bar(true), login: LoginItem(.enabled))
    defer { fixture.panel.window.close() }
    let enabled = try fixture.view("settings.capture.enabled", as: NSSwitch.self)
    let toggle = try fixture.view("settings.capture.login", as: NSSwitch.self)
    let retry = try fixture.view("settings.capture.login-retry", as: NSButton.self)
    await eventually { enabled.state == .on && toggle.state == .on && toggle.isEnabled }
    #expect(enabled.state == .on)
    #expect(await fixture.login.unregisters == 0)

    // The helper's Quit: the shared switch goes off in another process, then it announces it.
    await fixture.bar.setCaptureBarEnabled(false)
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName(CaptureBarIdentity.barQuitNotification as CFString), nil, nil, true)

    await eventually { enabled.state == .off && toggle.state == .off }
    #expect(enabled.state == .off)
    #expect(toggle.state == .off)
    #expect(!toggle.isEnabled)
    #expect(retry.isHidden)
    #expect(await fixture.login.current == .notRegistered)
    #expect(await fixture.login.unregisters == 1)
    #expect(fixture.panel.selectedSection == .capture)
}

// #1021 fix1 (audit M1): the helper writes the shared switch in its own process; Mado's cached App Group domain may
// still hold the old value when the Quit signal arrives, so Mado's read synchronises first, as the helper's does.

/// What the helper last wrote to the shared switch, in its own process.
private final class HelperWrite: @unchecked Sendable {
    var enabled = true
}

/// App Group defaults as another process left them: this process keeps its cached value until `synchronize()`.
private final class OtherProcessDefaults: UserDefaults {
    private var cached = true
    private let helper: HelperWrite
    init?(helper: HelperWrite) {
        self.helper = helper
        super.init(suiteName: "issue1021-\(UUID().uuidString)")
    }
    override func synchronize() -> Bool {
        cached = helper.enabled
        return true
    }
    override func bool(forKey defaultName: String) -> Bool { cached }
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1021MadoReadsTheSwitchTheHelperWroteInItsOwnProcess() async throws {
    let helper = HelperWrite()
    let preferences = AppGroupCaptureBarPreferences(defaults: { OtherProcessDefaults(helper: helper) })
    #expect(await preferences.isCaptureBarEnabled())
    // The helper's Quit writes off in its process, then announces it.
    helper.enabled = false
    #expect(await preferences.isCaptureBarEnabled() == false)
}

// #1021 fix1 (audit M2): overlapping refreshes while a removal is still open ask the system once.

private actor HeldLoginItem: CaptureLoginItemPort {
    var current: CaptureLoginItemStatus
    var unregisters = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var holdNext = true
    init(_ status: CaptureLoginItemStatus) { current = status }
    func status() -> CaptureLoginItemStatus { current }
    func register() { current = .enabled }
    func unregister() async {
        unregisters += 1
        if holdNext {
            holdNext = false
            await withCheckedContinuation { gate = $0 }
        }
        current = .notRegistered
    }
    func isHeld() -> Bool { gate != nil }
    func release() {
        gate?.resume()
        gate = nil
    }
    func openLoginItemsSettings() {}
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1021SettingsOverlappingRefreshesRemoveTheLoginItemOnce() async throws {
    let held = HeldLoginItem(.enabled)
    let preferences = InMemoryDisplayPreferencesStore()
    let panel = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: preferences),
        preferencesStore: preferences,
        defaults: UserDefaults(suiteName: "issue1021-\(UUID().uuidString)")!,
        capturePreferences: Bar(false), captureLocalize: { $0 },
        captureLoginItem: CaptureLoginItemSerializer(held),
        captureSignal: { _ in }, captureYieldActivation: { _ in })
    defer { panel.window.close() }
    panel.select(.capture)
    await eventually { await held.isHeld() }
    #expect(await held.isHeld())

    // More refreshes while the system has not answered the first removal: show, the Quit signal, 截图 selected again.
    panel.show()
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName(CaptureBarIdentity.barQuitNotification as CFString), nil, nil, true)
    panel.select(.capture)
    try? await Task.sleep(for: .milliseconds(200))
    await held.release()

    func find<T: NSView>(_ id: String, as: T.Type) throws -> T {
        func walk(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for child in view.subviews { if let found = walk(child) { return found } }
            return nil
        }
        return try #require(panel.window.contentView.flatMap(walk) as? T)
    }
    let toggle = try find("settings.capture.login", as: NSSwitch.self)
    let retry = try find("settings.capture.login-retry", as: NSButton.self)
    await eventually { toggle.state == .off }
    try? await Task.sleep(for: .milliseconds(200))
    #expect(toggle.state == .off)
    #expect(retry.isHidden)
    #expect(await held.current == .notRegistered)
    #expect(await held.unregisters == 1)
}

// #1021 fix1 (audit L3): a removal Mado could not make leaves one log line, with the error's type only.

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func append(_ line: String) { lock.withLock { stored.append(line) } }
    var lines: [String] { lock.withLock { stored } }
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1021MadoLogsARefusedRemovalWithTheErrorTypeOnly() async {
    let log = LogLines()
    let refused = SMAppServiceCaptureLoginItem(unregisterService: {
        throw NSError(domain: "/Users/someone/Library/Private", code: 22,
                      userInfo: [NSLocalizedDescriptionKey: "Operation not permitted at /Users/someone/Mado.app"])
    }, log: { log.append($0) })
    await #expect(throws: NSError.self) { try await refused.unregister() }
    #expect(log.lines == ["Mado could not remove the capture helper's login item: NSError"])

    let removed = SMAppServiceCaptureLoginItem(unregisterService: {}, log: { log.append($0) })
    try? await removed.unregister()
    #expect(log.lines.count == 1)
}
