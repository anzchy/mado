import AppKit
import Testing
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1011 (spec #1010, grilling on #984): the collapsed Capture Bar's menu bar icon shows a menu, 显示截图工具条 first,
// then 打开 Mado and 退出截图工具条 (owner: 「Click shows menu, Show Capture Bar first」, 「Approve as drafted」). Quit
// turns the shared switch off (AC-2: the helper really writes it, Settings shows it off), and a helper launch always
// starts with the bar shown at its saved position (owner: 「Reopen on relaunch/Open Mado」).

private func panel() -> NSPanel {
    NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
}

@MainActor private final class MenuStatusItem: CaptureStatusItemHandle {
    let menu: CaptureStatusMenu
    let perform: (CaptureStatusMenu.Action) -> Void
    var log: (String) -> Void = { _ in }
    var removed = false
    private var hidden = false
    init(menu: CaptureStatusMenu, perform: @escaping (CaptureStatusMenu.Action) -> Void) {
        self.menu = menu
        self.perform = perform
    }
    func remove() { removed = true; log("remove") }
    func setHidden(_ hidden: Bool) { self.hidden = hidden; log(hidden ? "hide" : "show") }
    var isOnScreen: Bool { !hidden }
}

@MainActor private final class MenuFixture {
    let bar = panel()
    var items: [MenuStatusItem] = []
    var log: [String] = []
    var opened = 0
    var quits = 0
    private(set) var controller: CaptureBarCollapseController!

    init() {
        controller = CaptureBarCollapseController(
            bar: bar, localize: { $0 },
            makeStatusItem: { [unowned self] _, _, menu, perform in
                let item = MenuStatusItem(menu: menu, perform: perform)
                item.log = { [unowned self] in log.append($0) }
                items.append(item)
                return item
            },
            openMado: { [unowned self] in opened += 1; log.append("open-mado") },
            quit: { [unowned self] in quits += 1; log.append("quit") },
            iconPoll: .milliseconds(1), iconSettle: .zero, sleep: { _ in await Task.yield() }, iconNeverLeft: {})
    }
}

// AC-3: the menu's items, order and labels, exactly as approved on #984, in both languages.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011IconMenuItemsOrderAndLabelsInBothLanguages() throws {
    let expected: [String: [String]] = ["en": ["Show Capture Bar", "Open Mado", "Quit Capture Bar"],
                                        "zh-Hans": ["显示截图工具条", "打开 Mado", "退出截图工具条"]]
    for locale in ["en", "zh-Hans"] {
        let catalog = try captureCatalog(locale)
        let titles = try #require(expected[locale])
        let menu = CaptureStatusMenu.make { catalog[$0] ?? "<missing \($0)>" }
        #expect(menu.entries == [.item(titles[0], .show), .item(titles[1], .openMado), .separator,
                                 .item(titles[2], .quit)], "\(locale)")
    }
}

// AC-3: a click on the collapsed icon offers the menu; each item does its own thing and only that.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011IconMenuRoutesShowOpenMadoAndQuit() throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.bar.orderFrontRegardless()
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    #expect(item.menu == CaptureStatusMenu.make { $0 })

    item.perform(.openMado)
    #expect(fixture.opened == 1)
    #expect(fixture.quits == 0)
    #expect(fixture.controller.isCollapsed && !fixture.bar.isVisible && !item.removed)

    item.perform(.show)
    #expect(!fixture.controller.isCollapsed && fixture.bar.isVisible && item.removed)
    #expect(fixture.opened == 1 && fixture.quits == 0)

    fixture.controller.collapse()
    let second = try #require(fixture.items.last)
    second.perform(.quit)
    #expect(fixture.quits == 1)
    #expect(fixture.opened == 1)
    // Quit does not bring the bar back first.
    #expect(fixture.controller.isCollapsed && !fixture.bar.isVisible)
}

// AC-3: the real status item shows an NSMenu built from the model on a click; it no longer restores the bar directly.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011SystemIconClickShowsTheMenuNotARestore() throws {
    var chosen: [CaptureStatusMenu.Action] = []
    let model = CaptureStatusMenu(entries: [.item("Show", .show), .item("Open", .openMado), .separator,
                                            .item("Quit", .quit)])
    let handle = SystemCaptureStatusItem.make(toolTip: "tip", label: "label", menu: model) { chosen.append($0) }
    defer { handle.remove() }
    let item = try #require(handle as? SystemCaptureStatusItem)
    #expect(item.clickAction == nil)
    let menu = try #require(item.menu)
    #expect(menu.items.map(\.title) == ["Show", "Open", "", "Quit"])
    #expect(menu.items[2].isSeparatorItem)
    #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
    menu.performActionForItem(at: 3)
    menu.performActionForItem(at: 1)
    menu.performActionForItem(at: 0)
    #expect(chosen == [.quit, .openMado, .show])
    // Hidden during a Capture and shown again: the new item has the same menu.
    item.setHidden(true)
    #expect(item.menu == nil)
    item.setHidden(false)
    #expect(item.menu?.items.map(\.title) == ["Show", "Open", "", "Quit"])
    #expect(item.clickAction == nil)
}

// Interaction row "Quit during a queued capture" (OQ-1): the Capture file is written without .atomic, so Quit waits
// for the Captures in flight to end and then quits once.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitChosenDuringACaptureWaitsForItToEnd() async throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    await fixture.controller.whileCapturing {
        fixture.log.append("capture")
        item.perform(.quit)
        #expect(fixture.quits == 0)
        fixture.log.append("saved")
    }
    #expect(fixture.quits == 1)
    #expect(fixture.log == ["hide", "capture", "saved", "show", "quit"])
}

// AC-2: the helper's port writes the shared switch, and Settings, reading the same value, shows it off.
private actor SuiteSwitchReader: CaptureBarPreferencePort {
    private let suite: String
    init(_ suite: String) { self.suite = suite }
    func isCaptureBarEnabled() -> Bool { UserDefaults(suiteName: suite)?.bool(forKey: CaptureBarIdentity.enabledKey) == true }
    func setCaptureBarEnabled(_ enabled: Bool) {}
    func capturePermissionState() -> CapturePermissionState? { .granted }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1011HelperSwitchPortWritesTheSharedValueSettingsReads() async throws {
    let suite = "issue1011-\(UUID().uuidString)"
    let shared = try #require(UserDefaults(suiteName: suite))
    defer { shared.removePersistentDomain(forName: suite) }
    shared.set(true, forKey: CaptureBarIdentity.enabledKey)
    let port = CaptureHelperSwitchPreferences(suiteName: suite)
    #expect(await port.isCaptureBarEnabled())

    let preferences = InMemoryDisplayPreferencesStore()
    let settings = SettingsPanelWindow(
        cache: ThumbnailDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        appearanceAdapter: WindowAppearanceAdapter(preferencesStore: preferences), preferencesStore: preferences,
        defaults: try #require(UserDefaults(suiteName: "issue1011-settings-\(UUID().uuidString)")),
        capturePreferences: SuiteSwitchReader(suite), captureLocalize: { $0 }, captureSignal: { _ in },
        captureYieldActivation: { _ in })
    defer { settings.window.close() }
    settings.select(.capture)
    func enabledSwitch(in root: NSView) -> NSSwitch? {
        if root.accessibilityIdentifier() == "settings.capture.enabled" { return root as? NSSwitch }
        return root.subviews.lazy.compactMap { enabledSwitch(in: $0) }.first
    }
    let toggle = try #require(settings.window.contentView.flatMap { enabledSwitch(in: $0) })
    await eventually { toggle.state == .on }
    #expect(toggle.state == .on)

    await port.setCaptureBarEnabled(false)
    #expect(shared.bool(forKey: CaptureBarIdentity.enabledKey) == false)
    #expect(shared.object(forKey: CaptureBarIdentity.enabledKey) != nil)
    #expect(await port.isCaptureBarEnabled() == false)
    // Settings reads the switch when its window becomes key again (it has no switchChanged observer).
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settings.window)
    await eventually { toggle.state == .off }
    #expect(toggle.state == .off)
}

/// Polls until `condition` holds or about two seconds pass.
@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

// AC-4: a helper launch starts with the bar shown, at the saved position, even when it quit collapsed.
private actor SavedLayout: CaptureBarLayoutPort {
    let saved: CGPoint?
    let collapsed: Bool
    init(saved: CGPoint?, collapsed: Bool) {
        self.saved = saved
        self.collapsed = collapsed
    }
    func origin(forArrangement key: String) -> CGPoint? { key == "A" ? saved : nil }
    func setOrigin(_ origin: CGPoint, forArrangement key: String) {}
    func isCollapsed() -> Bool { collapsed }
    func setCollapsed(_ collapsed: Bool) {}
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1011LaunchStartsExpandedAtTheSavedPositionEvenWhenSavedCollapsed() async {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    await CaptureBarLaunchLayout.restore(panel: fixture.bar, layout: SavedLayout(saved: CGPoint(x: 300, y: 500),
                                                                                collapsed: true),
                                         collapse: fixture.controller, arrangement: "A", visibleFrames: [visible],
                                         pointerVisibleFrame: visible)
    #expect(fixture.bar.isVisible)
    #expect(!fixture.controller.isCollapsed)
    #expect(fixture.items.isEmpty)
    #expect(fixture.bar.frame.origin == CGPoint(x: 300, y: 500))
}

// A collapse that lands before the launch restore finishes (the show / collapse shortcut) is kept.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011LaunchKeepsABarCollapsedMeanwhile() async {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    await CaptureBarLaunchLayout.restore(panel: fixture.bar, layout: SavedLayout(saved: nil, collapsed: false),
                                         collapse: fixture.controller, arrangement: "A", visibleFrames: [visible],
                                         pointerVisibleFrame: visible)
    #expect(fixture.controller.isCollapsed)
    #expect(!fixture.bar.isVisible)
    #expect(fixture.items.count == 1)
}

// #1011 fix1 F1: a Capture is admitted when it is asked for, before its first await (the helper reads the 「截图之后」
// preferences first). Quit chosen while an admitted Capture has not reached its read waits for it, and nothing is
// written half-way when the helper exits.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitChosenBeforeAnAdmittedCaptureReadsWaitsForIt() async throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    let admission = try #require(fixture.controller.admitCapture())
    // The Capture is suspended before its read; Quit is chosen from a menu left open.
    let resumeCapture = AsyncStream<Void>.makeStream()
    let capture = Task { @MainActor in
        for await _ in resumeCapture.stream { break }
        await fixture.controller.whileCapturing(admission) { fixture.log.append("capture") }
    }
    item.perform(.quit)
    #expect(fixture.quits == 0)
    resumeCapture.continuation.yield()
    await capture.value
    #expect(fixture.quits == 1)
    #expect(fixture.log == ["hide", "capture", "show", "quit"])
}

// An admitted Capture that ends before its read (it failed or was refused) still lets a pending Quit run, once.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitWaitsForAnAdmittedCaptureThatEndsWithoutReading() async throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    let admission = try #require(fixture.controller.admitCapture())
    item.perform(.quit)
    #expect(fixture.quits == 0)
    admission.end()
    admission.end()
    #expect(fixture.quits == 1)
    #expect(fixture.log.last == "quit")
}

// Once Quit is pending no new Capture starts: chosen with nothing in flight, or while a Capture still runs.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitPendingRefusesANewCapture() async throws {
    let idle = MenuFixture()
    defer { idle.bar.orderOut(nil) }
    idle.controller.collapse()
    try #require(idle.items.first).perform(.quit)
    #expect(idle.quits == 1)
    #expect(idle.controller.admitCapture() == nil)
    #expect(idle.quits == 1)

    let busy = MenuFixture()
    defer { busy.bar.orderOut(nil) }
    busy.controller.collapse()
    let item = try #require(busy.items.first)
    let running = try #require(busy.controller.admitCapture())
    item.perform(.quit)
    #expect(busy.controller.admitCapture() == nil)
    await busy.controller.whileCapturing(running) { busy.log.append("capture") }
    #expect(busy.quits == 1)
    #expect(busy.log == ["hide", "capture", "show", "quit"])
}

// #1011 fix1 (owner 2026-12-04: 「use the existing Capture Bar name, no new string」): the collapsed icon opens a menu,
// so it is named with the existing Capture Bar string and has no "click to show" tooltip, in both languages.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011CollapsedIconIsNamedCaptureBarWithNoTooltipInBothLanguages() throws {
    for (locale, name) in [("en", "Capture Bar"), ("zh-Hans", "截图工具条")] {
        let catalog = try captureCatalog(locale)
        var made: [(toolTip: String?, label: String)] = []
        let bar = panel()
        defer { bar.orderOut(nil) }
        let controller = CaptureBarCollapseController(
            bar: bar, localize: { catalog[$0] ?? "<missing \($0)>" },
            makeStatusItem: { toolTip, label, menu, perform in
                made.append((toolTip, label))
                return MenuStatusItem(menu: menu, perform: perform)
            })
        controller.collapse()
        try #require(made.count == 1, "\(locale)")
        #expect(made[0].toolTip == nil, "\(locale)")
        #expect(made[0].label == name, "\(locale)")
    }
}

// #1011 fix2 F2: Recognise Table hands the region to Mado after the read. The admission lasts until that handoff ends
// (delivered, refused or failed), so a Quit chosen meanwhile runs after it, once, and no table request is dropped.
// The icon still comes back when the read ends.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitChosenDuringATableHandoffRunsAfterItOnce() async throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    let admission = try #require(fixture.controller.admitCapture())
    let started = AsyncStream<Void>.makeStream()
    let finish = AsyncStream<Void>.makeStream()
    let capture = Task { @MainActor in
        await fixture.controller.whileCapturing(admission, { fixture.log.append("read"); return 7 }, then: { region in
            fixture.log.append("handoff-\(region)")
            started.continuation.yield()
            for await _ in finish.stream { break }
            fixture.log.append("delivered")
        })
    }
    for await _ in started.stream { break }
    item.perform(.quit)
    #expect(fixture.quits == 0)
    #expect(fixture.log == ["hide", "read", "show", "handoff-7"])
    finish.continuation.yield()
    await capture.value
    item.perform(.quit)
    #expect(fixture.quits == 1)
    #expect(fixture.log == ["hide", "read", "show", "handoff-7", "delivered", "quit"])
}

// Quit chosen during the read waits for the handoff too; a handoff that Mado refused (or that failed) still ends the
// admission when it returns.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitChosenDuringTheReadWaitsForARefusedHandoff() async throws {
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    let admission = try #require(fixture.controller.admitCapture())
    await fixture.controller.whileCapturing(admission, {
        fixture.log.append("read")
        item.perform(.quit)
    }, then: { _ in
        await Task.yield()
        fixture.log.append("refused")
    })
    #expect(fixture.quits == 1)
    #expect(fixture.log == ["hide", "read", "show", "refused", "quit"])
}

// A read that fails hands nothing off and still ends the admission: the pending Quit runs once.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011AFailedReadSkipsTheHandoffAndStillLetsQuitRun() async throws {
    struct ReadFailed: Error {}
    let fixture = MenuFixture()
    defer { fixture.bar.orderOut(nil) }
    fixture.controller.collapse()
    let item = try #require(fixture.items.first)
    let admission = try #require(fixture.controller.admitCapture())
    await #expect(throws: ReadFailed.self) {
        try await fixture.controller.whileCapturing(admission, {
            fixture.log.append("read")
            item.perform(.quit)
            throw ReadFailed()
        }, then: { _ in fixture.log.append("handoff") })
    }
    admission.end()
    #expect(fixture.quits == 1)
    #expect(fixture.log == ["hide", "read", "show", "quit"])
}

// #1011 fix2 #7b: once Quit is pending no selection starts either (a drag would lead to a Capture Quit refuses).
@MainActor @Test(.timeLimit(.minutes(3))) func issue1011QuitPendingRefusesANewSelection() async throws {
    let idle = MenuFixture()
    defer { idle.bar.orderOut(nil) }
    idle.controller.collapse()
    #expect(idle.controller.acceptsCaptures)
    try #require(idle.items.first).perform(.quit)
    #expect(!idle.controller.acceptsCaptures)

    let busy = MenuFixture()
    defer { busy.bar.orderOut(nil) }
    busy.controller.collapse()
    let running = try #require(busy.controller.admitCapture())
    #expect(busy.controller.acceptsCaptures)
    try #require(busy.items.first).perform(.quit)
    #expect(!busy.controller.acceptsCaptures)
    running.end()
    #expect(busy.quits == 1)
    #expect(!busy.controller.acceptsCaptures)
}
