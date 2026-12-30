import AppKit
import MadoApplication
import os

/// The menu bar icon shown while the Capture Bar is collapsed.
@MainActor protocol CaptureStatusItemHandle: AnyObject {
    func remove()
    func setHidden(_ hidden: Bool)
    var isOnScreen: Bool { get }
}

/// The collapsed icon's menu (#1011; owner on #984: 「Click shows menu, Show Capture Bar first」, strings 「Approve as
/// drafted」): 显示截图工具条, 打开 Mado, a separator, 退出截图工具条. No item has a key equivalent.
struct CaptureStatusMenu: Equatable {
    enum Action: Equatable { case show, collapse, openMado, quit }
    enum Entry: Equatable { case item(String, Action), separator }
    let entries: [Entry]

    static func make(localize: (String) -> String) -> CaptureStatusMenu {
        CaptureStatusMenu(entries: [.item(localize("Show Capture Bar"), .show), .item(localize("Open Mado"), .openMado),
                                    .separator, .item(localize("Quit Capture Bar"), .quit)])
    }

    /// The expanded bar's menu (#1012; owner on #984: 「bar: Collapse, Open Mado, Quit」): its right-click menu and the
    /// 「…」 button's. 收起到菜单栏, 打开 Mado, a separator, 退出截图工具条.
    static func bar(localize: (String) -> String) -> CaptureStatusMenu {
        CaptureStatusMenu(entries: [.item(localize("Collapse to Menu Bar"), .collapse),
                                    .item(localize("Open Mado"), .openMado), .separator,
                                    .item(localize("Quit Capture Bar"), .quit)])
    }
}

/// Collapse to the menu bar and restore (#685, grilling 2.2): the bar hides and a menu bar icon appears; the show /
/// collapse shortcut, or Show Capture Bar in the icon's menu (#1011), brings the bar back. The menu also opens Mado
/// and quits the Capture Bar.
@MainActor final class CaptureBarCollapseController {
    typealias StatusItemFactory = @MainActor (_ toolTip: String?, _ label: String, _ menu: CaptureStatusMenu,
                                              _ perform: @escaping (CaptureStatusMenu.Action) -> Void)
        -> CaptureStatusItemHandle

    private let bar: NSWindow
    private let localize: (String) -> String
    private let makeStatusItem: StatusItemFactory
    private let changed: (Bool) -> Void
    private let openMado: () -> Void
    private let quit: () -> Void
    /// Told at once when Quit is chosen (#1290 fix1), before the admitted Captures end.
    private let quitChosen: () -> Void
    /// Quit chosen while a Capture ran: it runs once the last Capture ends, so no Capture file is cut short.
    private var quitAfterCaptures = false
    /// Set by Quit (fix1 F1): from then on no new Capture is admitted.
    private var quitPending = false
    private var item: CaptureStatusItemHandle?

    var isCollapsed: Bool { item != nil }

    init(bar: NSWindow, localize: @escaping (String) -> String = { String(localized: String.LocalizationValue($0)) },
         makeStatusItem: @escaping StatusItemFactory = SystemCaptureStatusItem.make,
         changed: @escaping (Bool) -> Void = { _ in }, openMado: @escaping () -> Void = {},
         quit: @escaping () -> Void = {}, quitChosen: @escaping () -> Void = {}, iconPoll: Duration = .milliseconds(16),
         iconSettle: Duration = .milliseconds(300),
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         iconNeverLeft: @escaping @MainActor () -> Void = CaptureBarCollapseController.logIconNeverLeft) {
        self.bar = bar
        self.localize = localize
        self.makeStatusItem = makeStatusItem
        self.changed = changed
        self.openMado = openMado
        self.quit = quit
        self.quitChosen = quitChosen
        self.iconPoll = iconPoll
        self.iconSettle = iconSettle
        self.sleep = sleep
        self.iconNeverLeft = iconNeverLeft
    }

    func collapse() {
        guard item == nil, !hasQuitStarted else { return }
        bar.orderOut(nil)
        // A click shows the menu (#1011), so the icon has no "click to show" tooltip and is named with the existing
        // Capture Bar string (owner 2026-12-04: 「use the existing Capture Bar name, no new string」).
        item = makeStatusItem(nil, localize("Capture Bar"),
                              CaptureStatusMenu.make(localize: localize)) { [weak self] in self?.perform($0) }
        if reads > 0 { item?.setHidden(true) }  // collapsed mid-Capture: keep it out of this image too
        changed(true)
    }

    func restore() {
        guard let item, !hasQuitStarted else { return }
        item.remove()
        self.item = nil
        bar.orderFrontRegardless()
        changed(false)
    }

    func perform(_ action: CaptureStatusMenu.Action) {
        switch action {
        case .show: restore()
        case .collapse: collapse()
        case .openMado: openMado()
        case .quit:
            guard !quitPending else { return }
            quitPending = true
            quitChosen()
            if admitted > 0 { quitAfterCaptures = true } else { quit() }
        }
    }

    /// While quitting (#1290 fix1) neither the shortcut nor the menus bring the bar or its icon back, and no collapsed
    /// state is saved.
    func toggle() {
        guard !hasQuitStarted else { return }
        if isCollapsed { restore() } else { collapse() }
    }

    /// The helper started to quit (#1290), by any path: the bar and its icon go at once, while the quit still waits
    /// for withdrawals, and no new Capture is admitted. The collapsed state is not saved again.
    func quitStarted() {
        hasQuitStarted = true
        quitPending = true
        item?.remove()
        item = nil
        bar.orderOut(nil)
    }

    /// Captures admitted and not yet ended, including a Recognise Table handoff (fix2 F2); Quit waits for them.
    private var admitted = 0
    /// Captures reading the screen; the icon is hidden while at least one does.
    private var reads = 0
    private let iconPoll: Duration
    private let iconSettle: Duration
    private let sleep: @MainActor (Duration) async -> Void
    private let iconNeverLeft: @MainActor () -> Void

    /// About one second at the default poll, plus the 300 ms settle: an icon that never reports gone does not hold the
    /// Capture forever.
    static let iconWaitPolls = 60

    /// One line, no paths: the icon's window was still listed when the wait ran out.
    static func logIconNeverLeft() {
        Logger(subsystem: "io.github.anzchy.mado.capture-helper", category: "capture")
            .notice("The menu bar icon was still listed after the wait; capturing after the settle delay.")
    }

    /// Counts a Capture from the moment it is asked for, before its first await (#1011 fix1 F1): the helper reads the
    /// 「截图之后」 preferences before the Capture, and a Quit chosen meanwhile must still see it. Nil once Quit is
    /// pending, so no new Capture starts. The caller ends the admission on every path (`end()` is idempotent);
    /// `whileCapturing(_:_:)` ends it when its body returns or throws, `whileCapturing(_:_:then:)` after its handoff.
    func admitCapture() -> CaptureAdmission? {
        quitPending ? nil : count()
    }

    /// Runs one admitted Capture with the collapsed bar's menu bar icon out of the image (#685 fix r2 F1). On macOS 26
    /// the status item's window belongs to Control Center, so no filter on the helper's own windows can exclude it: the
    /// icon is hidden, the helper waits until the window server no longer lists it and then a settle delay for the
    /// fade-out (fix r4), the Capture runs, and the icon comes back on every exit path (saved, failed or cancelled). The
    /// collapsed state itself does not change; a Capture with the bar shown waits for nothing.
    ///
    /// Overlapping Captures (fix r5 F1): every caller awaits the same hide-and-settle, and the bodies run one at a
    /// time in arrival order, so a second Capture neither reads the fading icon nor overtakes the first and leaves it
    /// to fail as busy. The icon comes back once, after the last one ends.
    ///
    /// Every Capture is admitted first (`admitCapture()`), so none starts once Quit is pending. The 1-argument form
    /// the tests use lives in the test target (#1011 fix2 #5), so no helper code can call it.
    func whileCapturing<T>(_ admission: CaptureAdmission, _ body: @MainActor () async throws -> T) async rethrows -> T {
        defer { admission.end() }
        return try await reading(body)
    }

    /// Runs an admitted Capture's read, then hands its result off, and ends the admission only after the handoff
    /// returns (#1011 fix2 F2): Recognise Table's request to Mado is written and delivered after the read, and a Quit
    /// chosen meanwhile must not cut it off. The icon comes back when the read ends, not after the handoff. A read
    /// that throws hands nothing off; the admission ends on every path.
    func whileCapturing<T>(_ admission: CaptureAdmission, _ body: @MainActor () async throws -> T,
                           then handOff: @MainActor (T) async -> Void) async rethrows {
        defer { admission.end() }
        await handOff(try await reading(body))
    }

    private func reading<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        reads += 1
        defer { readEnded() }
        // Hidden here, not on admission: a Capture admitted and ended before its read leaves no hide in flight that
        // could hide the icon again after the last Capture showed it.
        if iconGone == nil, let item { iconGone = Task { await hideAndSettle(item) } }
        await takeTurn()
        defer { endTurn() }
        await iconGone?.value
        return try await body()
    }

    /// Set by `quitStarted()`: collapse, restore and the toggle do nothing from then on.
    private(set) var hasQuitStarted = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once no admitted Capture is left (#1290 fix1): every quit waits here for the user's work.
    func whenIdle() async {
        guard admitted > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Whether a new Capture or selection may start (#1011 fix2 #7b): false once Quit is pending, as `admitCapture()`.
    var acceptsCaptures: Bool { !quitPending }

    private func count() -> CaptureAdmission {
        admitted += 1
        return CaptureAdmission { [weak self] in self?.captureEnded() }
    }

    /// The icon comes back after the last read.
    private func readEnded() {
        reads -= 1
        guard reads == 0 else { return }
        iconGone = nil
        item?.setHidden(false)
    }

    /// The helper's wait for running Captures ran out (#1290 fix2, `CaptureHelperTermination.selfQuitBound`): a Quit
    /// chosen while they ran goes on now, once; the Captures still running are not waited for.
    func quitWithoutWaiting() {
        guard quitAfterCaptures else { return }
        quitAfterCaptures = false
        quit()
    }

    /// A Quit chosen while Captures were admitted runs after the last one ends, once; every `whenIdle()` returns then.
    private func captureEnded() {
        admitted -= 1
        guard admitted == 0 else { return }
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
        guard quitAfterCaptures else { return }
        quitAfterCaptures = false
        quit()
    }

    /// The hide-and-settle in flight, shared by every Capture until the last one ends.
    private var iconGone: Task<Void, Never>?
    /// Whether a Capture body holds the turn, and the callers waiting for it in arrival order.
    private var turnTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func takeTurn() async {
        guard turnTaken else { turnTaken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func endTurn() {
        if waiting.isEmpty { turnTaken = false } else { waiting.removeFirst().resume() }
    }

    private func hideAndSettle(_ item: CaptureStatusItemHandle) async {
        item.setHidden(true)
        var polls = 0
        var listed = true
        while polls < Self.iconWaitPolls {
            listed = item.isOnScreen
            guard listed else { break }
            polls += 1
            await sleep(iconPoll)
        }
        if listed { iconNeverLeft() }
        // The compositor's fade-out can outlive the window list (fix r4, smoke685-20261115d 5.3).
        await sleep(iconSettle)
    }
}

/// One admitted Capture (#1011 fix1 F1): `end()` ends it; a second call does nothing.
@MainActor final class CaptureAdmission {
    private var ended: (() -> Void)?

    fileprivate init(ended: @escaping () -> Void) {
        self.ended = ended
    }

    func end() {
        let ended = ended
        self.ended = nil
        ended?()
    }
}

/// An `NSStatusItem` with the capture glyph and the collapsed bar's menu, which a click shows (#1011).
///
/// Hiding removes the item from the status bar and showing makes a new one, rather than `isVisible = false`, which
/// AppKit saves under the item's autosave name: a helper that quit mid-Capture would come back with no icon.
@MainActor final class SystemCaptureStatusItem: NSObject, CaptureStatusItemHandle {
    private var item: NSStatusItem?
    private let toolTip: String?
    private let label: String
    private let model: CaptureStatusMenu
    private let action: (CaptureStatusMenu.Action) -> Void
    private var removed = false
    /// The window-server windows that drew the icon when it was hidden (on macOS 26 they belong to Control Center).
    private var hiddenWindowIDs: Set<CGWindowID> = []

    private init(toolTip: String?, label: String, menu: CaptureStatusMenu,
                 action: @escaping (CaptureStatusMenu.Action) -> Void) {
        self.toolTip = toolTip
        self.label = label
        model = menu
        self.action = action
        super.init()
        item = makeItem()
    }

    static func make(toolTip: String?, label: String, menu: CaptureStatusMenu,
                     perform: @escaping (CaptureStatusMenu.Action) -> Void) -> CaptureStatusItemHandle {
        SystemCaptureStatusItem(toolTip: toolTip, label: label, menu: menu, action: perform)
    }

    /// The menu a click on the icon shows; nil when the item is hidden or has none.
    var menu: NSMenu? { item?.menu }
    /// What a click on the icon calls directly; nil when the click shows the menu.
    var clickAction: Selector? { item?.button?.action }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: label)
            button.toolTip = toolTip
            button.setAccessibilityLabel(label)
            button.setAccessibilityIdentifier("capture.status-item")
        }
        item.menu = makeMenu()
        return item
    }

    /// A new menu for every new item: the item is made again each time it comes back after a Capture.
    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, entry) in model.entries.enumerated() {
            switch entry {
            case .separator: menu.addItem(.separator())
            case .item(let title, _):
                let item = NSMenuItem(title: title, action: #selector(chose(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func chose(_ sender: NSMenuItem) {
        guard model.entries.indices.contains(sender.tag), case .item(_, let chosen) = model.entries[sender.tag] else { return }
        action(chosen)
    }

    func remove() {
        removed = true
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    func setHidden(_ hidden: Bool) {
        if hidden {
            guard let item else { return }
            hiddenWindowIDs = Self.menuBarWindowIDs(drawing: item.button?.window)
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        } else {
            guard item == nil, !removed else { return }
            hiddenWindowIDs = []
            item = makeItem()
        }
    }

    /// Shown, or hidden but one of the windows that drew it is still on screen.
    var isOnScreen: Bool {
        guard item == nil else { return true }
        return !hiddenWindowIDs.isDisjoint(with: Self.onScreenWindows().map(\.id))
    }

    /// The item's own window, and any status-level window at the same place (macOS 26 draws the item in a Control
    /// Center window, "Item-0" at layer 25).
    private static func menuBarWindowIDs(drawing window: NSWindow?) -> Set<CGWindowID> {
        guard let window else { return [] }
        var ids: Set<CGWindowID> = []
        if let own = CGWindowID(exactly: window.windowNumber), own > 0 { ids.insert(own) }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = window.frame
        let bounds = CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
        let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
        for candidate in onScreenWindows() {
            guard candidate.layer == statusLayer, candidate.bounds.insetBy(dx: -1, dy: -1).contains(bounds)
                    || bounds.insetBy(dx: -1, dy: -1).contains(candidate.bounds) else { continue }
            ids.insert(candidate.id)
        }
        return ids
    }

    private static func onScreenWindows() -> [(id: CGWindowID, layer: Int, bounds: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw) else { return nil }
            return (id, layer, bounds)
        }
    }
}

/// The helper's side of the shared Capture Bar switch: the App Group value Settings reads (#1011: Quit Capture Bar
/// writes it off). A write posts no switchChanged: this helper is the only observer and would ask to exit a second time;
/// Settings reads the value when it is shown, when 截图 is selected and when its window becomes key.
actor CaptureHelperSwitchPreferences: CaptureBarPreferencePort {
    private let defaults: UserDefaults?

    init(suiteName: String = CaptureBarIdentity.appGroupID) {
        defaults = UserDefaults(suiteName: suiteName)
    }

    func isCaptureBarEnabled() -> Bool {
        defaults?.synchronize()
        return defaults?.bool(forKey: CaptureBarIdentity.enabledKey) == true
    }

    func setCaptureBarEnabled(_ enabled: Bool) {
        defaults?.set(enabled, forKey: CaptureBarIdentity.enabledKey)
        defaults?.synchronize()
    }
}

/// The bar as the helper launches it: the saved origin for this display arrangement, clamped on screen, and the bar
/// shown. A launch never starts collapsed (#1011; owner on #984: 「Reopen on relaunch/Open Mado」): the saved collapsed
/// flag is still written but not read here, so a bar lost behind a notch comes back on the next launch. A collapse
/// that landed while the restore ran (the show / collapse shortcut) is kept.
@MainActor enum CaptureBarLaunchLayout {
    static func restore(panel: NSWindow, layout: any CaptureBarLayoutPort, collapse: CaptureBarCollapseController?,
                        arrangement: String, visibleFrames: [CGRect], pointerVisibleFrame: CGRect) async {
        if let saved = await layout.origin(forArrangement: arrangement) {
            panel.setFrameOrigin(CaptureBarPlacement.origin(saved: saved, barSize: panel.frame.size,
                                                            visibleFrames: visibleFrames,
                                                            pointerVisibleFrame: pointerVisibleFrame))
        }
        // A quit that started while the layout was read keeps the bar hidden (#1290 fix1).
        if collapse?.isCollapsed != true, collapse?.hasQuitStarted != true { panel.orderFrontRegardless() }
    }
}
