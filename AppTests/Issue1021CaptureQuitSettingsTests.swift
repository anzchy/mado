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
