import AppKit
import Testing
import MadoApplication

// #985 (CAP-01, triage on #985: owner 「Drawn tooltip, no new wording」): the Capture Bar draws its own tooltip, because
// AppKit shows no `toolTip` for the bar's non-activating panel in an accessory helper. These tests drive the bar with a
// fake timer and a fake presenter; no window is ever ordered on screen and no real menu is ever popped up. The real
// timer, the real panel and the real screens are paired below; the on-screen show is the delegator's device check.

private typealias Content = CaptureBarTooltip.Content

/// A timer the test fires by hand. `fireIncludingCancelled()` also runs cancelled items: a timer that had already
/// dequeued its fire when it was cancelled.
@MainActor private final class FakeScheduler {
    final class Item: CaptureBarTooltipTimer {
        let delay: Double
        let work: @MainActor () -> Void
        var cancelled = false
        var ran = false
        init(delay: Double, work: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.work = work
        }
        func cancel() { cancelled = true }
    }

    var items: [Item] = []
    var live: [Item] { items.filter { !$0.cancelled && !$0.ran } }

    var schedule: CaptureBarTooltipScheduler {
        { [unowned self] delay, work in
            let item = Item(delay: delay, work: work)
            items.append(item)
            return item
        }
    }

    func fire() {
        for item in live {
            item.ran = true
            item.work()
        }
    }

    func fireIncludingCancelled() {
        for item in items where !item.ran {
            item.ran = true
            item.work()
        }
    }
}

/// One visible slot. The size depends on the content, so the origin does too.
@MainActor private final class FakePresenter: CaptureBarTooltipPresenting {
    var visible: (content: Content, origin: CGPoint)?
    var showCount = 0
    var hideCount = 0

    func size(for content: Content) -> CGSize {
        let name: CGFloat = 10 + 7 * CGFloat(content.name.count)
        var keys: CGFloat = 0
        if let shortcut = content.shortcut { keys = 8 + 7 * CGFloat(shortcut.count) }
        return CGSize(width: name + keys, height: 22)
    }

    func show(_ content: Content, at origin: CGPoint) {
        visible = (content, origin)
        showCount += 1
    }

    func hide() {
        visible = nil
        hideCount += 1
    }
}

private let main985 = CGRect(x: 0, y: 0, width: 1440, height: 875)
private let buttonIDs985 = ["capture.region", "capture.window", "capture.screen", "capture.text", "capture.table",
                            "capture.mado", "capture.collapse", "capture.more"]
private let ids985 = ["capture.grip"] + buttonIDs985
private let english985 = ["capture.grip": "Drag Capture Bar", "capture.region": "Region Capture",
                          "capture.window": "Window Capture", "capture.screen": "Full Screen Capture",
                          "capture.text": "Capture and Recognise Text", "capture.table": "Capture and Recognise Table",
                          "capture.mado": "Open Mado", "capture.collapse": "Collapse to Menu Bar", "capture.more": "More"]
private let chinese985 = ["capture.grip": "拖动工具条", "capture.region": "区域截图", "capture.window": "窗口截图",
                          "capture.screen": "全屏截图", "capture.text": "截图并识别文字", "capture.table": "截图并识别表格",
                          "capture.mado": "打开 Mado", "capture.collapse": "收起到菜单栏", "capture.more": "更多"]

@MainActor private final class Rig985 {
    let scheduler = FakeScheduler()
    let presenter = FakePresenter()
    var frames: [CGRect] = [main985]
    var shownMenus: [NSMenu] = []
    var drags = 0
    var dragSaw: [Content?] = []
    var actions: [String: Int] = [:]
    var seen: [String: [Content?]] = [:]
    let panel: NSPanel
    var bar: CaptureBarView!

    init(origin: CGPoint = CGPoint(x: 400, y: 700), localize: @escaping (String) -> String = { $0 },
         shortcuts: [String: String] = [:], enabled: Bool = true, inWindow: Bool = true) {
        panel = NSPanel(contentRect: NSRect(x: origin.x, y: origin.y, width: 333, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        func action(_ id: String) -> () -> Void {
            { [unowned self] in
                actions[id, default: 0] += 1
                seen[id, default: []].append(presenter.visible?.content)
            }
        }
        bar = CaptureBarView(localize: localize, captureAction: action("capture.screen"),
                             regionAction: action("capture.region"), windowAction: action("capture.window"),
                             recognizeAction: enabled ? action("capture.text") : nil,
                             tableAction: enabled ? action("capture.table") : nil,
                             collapseAction: action("capture.collapse"),
                             madoAction: enabled ? action("capture.mado") : nil,
                             menuAction: enabled ? { _ in } : nil,
                             showMenu: { [unowned self] menu, _ in
                                 shownMenus.append(menu)
                                 actions["capture.more", default: 0] += 1
                                 seen["capture.more", default: []].append(presenter.visible?.content)
                             },
                             shortcuts: shortcuts, tooltipPresenter: presenter, tooltipScheduler: scheduler.schedule,
                             visibleFrames: { [unowned self] in frames },
                             gripDrag: { [unowned self] _, _ in
                                 drags += 1
                                 dragSaw.append(presenter.visible?.content)
                             })
        if inWindow { panel.contentView = bar }
    }

    func control(_ id: String) -> NSView {
        bar.subviews.first { $0.accessibilityIdentifier() == id }!
    }

    func button(_ id: String) -> NSButton { control(id) as! NSButton }

    func area(_ id: String) -> NSTrackingArea? {
        bar.trackingAreas.first { $0.userInfo?["id"] as? String == id }
    }

    /// What AppKit does: an enter or exit event to the tracking area's owner. Exits come from outside the control.
    func enter(_ id: String) {
        let c = control(id).frame
        deliver(.mouseEntered, id, at: NSPoint(x: c.midX, y: c.midY))
    }

    func exit(_ id: String, at point: NSPoint = NSPoint(x: -50, y: -50)) {
        deliver(.mouseExited, id, at: point)
    }

    private func deliver(_ type: NSEvent.EventType, _ id: String, at point: NSPoint) {
        guard let area = area(id), let owner = area.owner as? NSResponder,
              let event = NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil) else {
            Issue.record("no tracking area for \(id)")
            return
        }
        if type == .mouseEntered { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
    }

    func gripDown() {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
        control("capture.grip").mouseDown(with: event)
    }

    func openBarMenu() {
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: bar.menu)
    }

    func closeBarMenu() {
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: bar.menu)
    }

    func screenRect(_ id: String) -> CGRect {
        let view = control(id)
        return panel.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985BarInstallsOneTrackingAreaPerControl() throws {
    let rig = Rig985()
    rig.bar.updateTrackingAreas()
    rig.bar.updateTrackingAreas()
    let areas = rig.bar.trackingAreas.filter { $0.userInfo?["id"] is String }
    #expect(areas.count == 9)
    #expect(Set(areas.compactMap { $0.userInfo?["id"] as? String }) == Set(ids985))
    for area in areas {
        let id = try #require(area.userInfo?["id"] as? String)
        #expect(area.options == [.activeAlways, .mouseEnteredAndExited], "\(id)")
        #expect(area.rect == rig.control(id).frame, "\(id)")
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985EnterShowsNothingUntilTheDelayFiresThenOneTooltip() {
    let rig = Rig985(shortcuts: ["capture.region": "⌃⌥1"])
    rig.enter("capture.region")
    #expect(rig.presenter.showCount == 0)
    #expect(rig.presenter.visible == nil)
    #expect(rig.scheduler.live.map(\.delay) == [CaptureBarTooltip.showDelay])
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: "⌃⌥1"))
    #expect(rig.presenter.showCount == 1)
    rig.exit("capture.region")
    rig.enter("capture.window")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content == Content(name: "Window Capture", shortcut: nil))
    #expect(rig.presenter.showCount == 2)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985ExitIsRoutedByTrackingAreaNotPointerLocation() {
    let rig = Rig985()
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible != nil)
    let window = rig.control("capture.window").frame
    rig.exit("capture.region", at: NSPoint(x: window.midX, y: window.midY))
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.hideCount >= 1)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue985TooltipNamesComeFromTheCatalogForAllNineControls(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let names = locale == "en" ? english985 : chinese985
    let rig = Rig985(localize: { catalog[$0] ?? "<missing \($0)>" }, shortcuts: ["capture.region": "⌃⌥1"])
    for id in ids985 {
        rig.enter(id)
        rig.scheduler.fire()
        #expect(rig.presenter.visible?.content.name == names[id], "\(locale) \(id)")
        #expect(rig.presenter.visible?.content.shortcut == (id == "capture.region" ? "⌃⌥1" : nil), "\(locale) \(id)")
        rig.exit(id)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985TooltipOriginIsTheModelOriginFromTheControlsScreenRect() {
    // Region sits at x 38…72, y 4…36 in the bar; no shortcut: 108 × 22.
    let a = Rig985()
    a.enter("capture.region")
    a.scheduler.fire()
    #expect(a.presenter.visible?.origin == CGPoint(x: 438, y: 672))
    // 10 pt above the bar's bottom: no room below, so above the control.
    let b = Rig985(origin: CGPoint(x: 400, y: 10))
    b.enter("capture.region")
    b.scheduler.fire()
    #expect(b.presenter.visible?.origin == CGPoint(x: 438, y: 56))
    // A display 500 wide and a shortcut (137 wide): clamped to its right edge.
    let c = Rig985(shortcuts: ["capture.region": "⌃⌥1"])
    c.frames = [CGRect(x: 0, y: 0, width: 500, height: 875)]
    c.enter("capture.region")
    c.scheduler.fire()
    #expect(c.presenter.visible?.origin == CGPoint(x: 363, y: 672))
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985VisibleFramesAreReadAtShowTime() {
    let rig = Rig985()
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.origin == CGPoint(x: 438, y: 672))
    rig.exit("capture.region")
    rig.frames = [CGRect(x: 0, y: 0, width: 520, height: 875)]
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.origin == CGPoint(x: 412, y: 672))
    rig.frames = [main985]
    rig.bar.setShortcuts(["capture.region": "⌃⌥1"])
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: "⌃⌥1"))
    #expect(rig.presenter.visible?.origin == CGPoint(x: 438, y: 672))
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985DefaultVisibleFramesAreTheScreensVisibleFrames() {
    #expect(CaptureBarTooltipController.defaultVisibleFrames() == NSScreen.screens.map(\.visibleFrame))
    #expect(!CaptureBarTooltipController.defaultVisibleFrames().isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985RebindAndClearUpdateAPendingAndAShownTooltip() {
    let rig = Rig985(shortcuts: ["capture.region": "⌃⌥1"])
    rig.frames = [CGRect(x: 0, y: 0, width: 500, height: 875)]
    rig.enter("capture.region")
    rig.scheduler.fire()
    let first = rig.presenter.visible
    #expect(first?.content == Content(name: "Region Capture", shortcut: "⌃⌥1"))
    #expect(first?.origin == CGPoint(x: 363, y: 672))
    let scheduled = rig.scheduler.items.count
    rig.bar.setShortcuts(["capture.region": "⌃⌥⇧⌘9"])
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: "⌃⌥⇧⌘9"))
    #expect(rig.presenter.visible?.origin == CGPoint(x: 349, y: 672))
    #expect(rig.button("capture.region").toolTip == "Region Capture ⌃⌥⇧⌘9")
    rig.bar.setShortcuts([:])
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: nil))
    #expect(rig.presenter.visible?.origin == CGPoint(x: 392, y: 672))
    #expect(rig.button("capture.region").toolTip == "Region Capture")
    rig.bar.setShortcuts(["capture.region": "⌃⌥1"])
    #expect(rig.presenter.visible?.content == first?.content)
    #expect(rig.presenter.visible?.origin == first?.origin)
    #expect(rig.scheduler.items.count == scheduled)
    // Pending: the shortcut is read when the tooltip shows.
    rig.exit("capture.region")
    rig.enter("capture.region")
    rig.bar.setShortcuts(["capture.region": "⌃⌥9"])
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: "⌃⌥9"))
    #expect(rig.scheduler.items.count == scheduled + 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985SetShortcutsNeverShowsAHiddenOrPendingTooltip() {
    for hide in ["hideTooltip", "press"] {
        let rig = Rig985(shortcuts: ["capture.region": "⌃⌥1"])
        rig.enter("capture.region")
        rig.scheduler.fire()
        if hide == "press" { rig.button("capture.region").performClick(nil) } else { rig.bar.hideTooltip() }
        let scheduled = rig.scheduler.items.count
        rig.bar.setShortcuts(["capture.region": "⌘9"])
        #expect(rig.presenter.visible == nil, "\(hide)")
        #expect(rig.presenter.showCount == 1, "\(hide)")
        #expect(rig.scheduler.items.count == scheduled, "\(hide)")
    }
    let rig = Rig985(shortcuts: ["capture.region": "⌃⌥1"])
    rig.enter("capture.region")
    rig.bar.setShortcuts(["capture.region": "⌘9"])
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.showCount == 0)
    #expect(rig.scheduler.items.count == 1)
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content == Content(name: "Region Capture", shortcut: "⌘9"))
    #expect(rig.presenter.showCount == 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985EveryHideEventCancelsBeforeShowAndHidesAfterShow() {
    let events: [(String, String, (Rig985) -> Void)] = [
        ("exit", "capture.region", { $0.exit("capture.region") }),
        ("press", "capture.region", { $0.button("capture.region").performClick(nil) }),
        ("grip", "capture.grip", { $0.gripDown() }),
        ("hideTooltip", "capture.region", { $0.bar.hideTooltip() }),
        ("removal", "capture.region", { $0.panel.contentView = NSView() })
    ]
    for (name, id, event) in events {
        for shownFirst in [false, true] {
            let rig = Rig985()
            rig.enter(id)
            if shownFirst {
                rig.scheduler.fire()
                #expect(rig.presenter.visible != nil, "\(name)")
            }
            event(rig)
            #expect(rig.presenter.visible == nil, "\(name) shown=\(shownFirst)")
            rig.scheduler.fireIncludingCancelled()
            #expect(rig.presenter.visible == nil, "\(name) shown=\(shownFirst): a stale fire showed it")
            #expect(rig.presenter.showCount == (shownFirst ? 1 : 0), "\(name) shown=\(shownFirst)")
            if name == "grip" {
                #expect(rig.drags == 1)
                #expect(rig.dragSaw.count == 1 && rig.dragSaw[0] == nil, "the drag starts with the tooltip hidden")
            }
            if name == "press" { #expect(rig.actions["capture.region"] == 1) }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985ButtonActionsRunWithTheTooltipAlreadyHidden() {
    let rig = Rig985()
    for id in buttonIDs985 {
        rig.enter(id)
        rig.scheduler.fire()
        #expect(rig.presenter.visible?.content.name == english985[id], "\(id)")
        rig.button(id).performClick(nil)
        #expect(rig.presenter.visible == nil, "\(id)")
        rig.exit(id)
    }
    #expect(Set(rig.seen.keys) == Set(buttonIDs985))
    for id in buttonIDs985 {
        #expect(rig.seen[id]?.count == 1 && rig.seen[id]?[0] == nil, "\(id) ran with the tooltip still shown")
        #expect(rig.actions[id] == 1, "\(id)")
    }
}

// Fix round 1, M1 (#985): while the bar menu tracks, a hover shows nothing (a `.screenSaver` tooltip would sit over
// the menu); the next hover after the menu closes shows again.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985OpeningTheBarMenuHidesTheTooltip() throws {
    let rig = Rig985()
    #expect(rig.bar.menu != nil)
    rig.enter("capture.region")
    rig.scheduler.fire()
    rig.openBarMenu()
    #expect(rig.presenter.visible == nil)
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.visible == nil)
    // Pending: called off.
    rig.closeBarMenu()
    rig.exit("capture.region")
    rig.enter("capture.window")
    rig.openBarMenu()
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.showCount == 1)
    // A hover while the menu is open: nothing (M1).
    rig.exit("capture.window")
    rig.enter("capture.window")
    rig.scheduler.fire()
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.showCount == 1)
    rig.closeBarMenu()
    // Another menu's begin and end change nothing.
    rig.exit("capture.window")
    rig.enter("capture.region")
    rig.scheduler.fire()
    NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
    #expect(rig.presenter.visible?.content.name == "Region Capture")
    // After the bar menu closes, the next hover shows again.
    rig.openBarMenu()
    rig.closeBarMenu()
    rig.exit("capture.region")
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content.name == "Region Capture")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985Fix1NoTooltipWhileTheBarMenuTracks() {
    let rig = Rig985(shortcuts: ["capture.window": "⌃⌥2"])
    rig.openBarMenu()
    // begin → enter → fire: nothing, on every control, and no show is left waiting.
    for id in ids985 {
        rig.enter(id)
        rig.scheduler.fireIncludingCancelled()
        #expect(rig.presenter.visible == nil, "\(id) during tracking")
        rig.exit(id)
    }
    rig.enter("capture.window")
    rig.scheduler.fireIncludingCancelled()
    rig.bar.setShortcuts(["capture.window": "⌘⇧2"])  // a rebind during tracking shows nothing either
    #expect(rig.presenter.showCount == 0)
    #expect(rig.scheduler.live.isEmpty)
    // Another menu ending does not end the bar menu's tracking.
    NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
    rig.exit("capture.window")
    rig.enter("capture.window")
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.showCount == 0)
    // end: the pointer still resting on the control shows nothing until the next enter.
    rig.closeBarMenu()
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.showCount == 0)
    // end → enter → fire: the tooltip.
    rig.exit("capture.window")
    rig.enter("capture.window")
    #expect(rig.presenter.visible == nil)
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content == Content(name: "Window Capture", shortcut: "⌘⇧2"))
    // A second tracking round suppresses again.
    rig.openBarMenu()
    #expect(rig.presenter.visible == nil)
    rig.exit("capture.window")
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible == nil)
    rig.closeBarMenu()
    rig.exit("capture.region")
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content.name == "Region Capture")
}

// Fix round 1, M2 (#985): the tooltip is kept on the bar's display, whichever control is hovered. Displays A
// [0, 1000] and B [1000, 2000]; the bar (333 × 40 at 800, 600) is 200 pt on A, 133 on B.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985Fix1StraddlingBarKeepsTheTooltipOnTheBarsDisplay() {
    let a = CGRect(x: 0, y: 0, width: 1000, height: 900), b = CGRect(x: 1000, y: 0, width: 1000, height: 900)
    for frames in [[a, b], [b, a]] {
        let rig = Rig985(origin: CGPoint(x: 800, y: 600))
        rig.frames = frames
        #expect(rig.screenRect("capture.more") == CGRect(x: 1095, y: 604, width: 34, height: 32))
        for id in ids985 {
            rig.enter(id)
            rig.scheduler.fire()
            let shown = rig.presenter.visible
            let size = rig.presenter.size(for: shown?.content ?? Content(name: "", shortcut: nil))
            let control = rig.screenRect(id)
            #expect(shown?.origin == CGPoint(x: min(control.minX, a.maxX - size.width), y: 572), "\(id)")
            rig.exit(id)
        }
        // More: 38 wide, clamped to A's right edge, not placed on B.
        rig.enter("capture.more")
        rig.scheduler.fire()
        #expect(rig.presenter.visible?.origin == CGPoint(x: 962, y: 572))
    }
}

// Fix round 1, M6 (#985): every selection start hides the tooltip first. The bar's buttons hide it themselves; a
// global shortcut and Mado's table request (`tableSelectNotification`) reach the helper's `startSelection`, which
// calls `CaptureBarView.selectionStarts(on:)` before anything else.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985Fix1SelectionStartHidesTheTooltip() throws {
    let rig = Rig985()
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible != nil)
    CaptureBarView.selectionStarts(on: rig.bar)
    #expect(rig.presenter.visible == nil)
    // Waiting: called off, even a fire already on its way.
    rig.exit("capture.region")
    rig.enter("capture.window")
    CaptureBarView.selectionStarts(on: rig.bar)
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.visible == nil)
    #expect(rig.presenter.showCount == 1)
    CaptureBarView.selectionStarts(on: nil)  // no bar: nothing to hide, no crash
    // The next hover shows again.
    rig.exit("capture.window")
    rig.enter("capture.window")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content.name == "Window Capture")
}

/// The helper's `startSelection` is not in the test bundle (CaptureHelperMain.swift is the helper's @main): its
/// first statement is read from the source.
@Test(.timeLimit(.minutes(3))) func issue985Fix1HelperStartSelectionHidesTheTooltipFirst() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("App/CaptureHelper/CaptureHelperMain.swift"),
                            encoding: .utf8)
    let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    let start = try #require(lines.firstIndex { $0.hasPrefix("private func startSelection(") })
    let body = lines[(start + 1)...].filter { !$0.isEmpty && !$0.hasPrefix("//") }
    #expect(body.first == "CaptureBarView.selectionStarts(on: bar)")
    // Both other routes go through it: Mado's table request and the shortcuts' selections.
    #expect(source.contains("case CaptureBarIdentity.tableSelectNotification: startSelection(.region, purpose: .recogniseTable)"))
    #expect(source.contains("case .selectRegion(let purpose): startSelection(.region, purpose: purpose)"))
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985HideIsIdempotentAndReEnterShowsAgain() {
    let rig = Rig985()
    for _ in 0..<3 { rig.bar.hideTooltip() }
    #expect(rig.presenter.visible == nil)
    rig.enter("capture.region")
    rig.scheduler.fire()
    for _ in 0..<3 {
        rig.bar.hideTooltip()
        #expect(rig.presenter.visible == nil)
    }
    rig.exit("capture.region")
    rig.enter("capture.region")
    rig.scheduler.fire()
    #expect(rig.presenter.visible?.content.name == "Region Capture")
    #expect(rig.presenter.showCount == 2)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985LateExitFromAPreviousControlDoesNotAffectTheCurrentOne() {
    let a = Rig985()
    a.enter("capture.region")
    a.scheduler.fire()
    a.enter("capture.window")
    #expect(a.presenter.visible == nil, "moving on hides the old tooltip and waits again")
    #expect(a.scheduler.live.count == 1)
    a.exit("capture.region")
    #expect(a.scheduler.live.count == 1, "a late exit from the old control calls off nothing")
    a.scheduler.fire()
    #expect(a.presenter.visible?.content.name == "Window Capture")
    let b = Rig985()
    b.enter("capture.region")
    b.enter("capture.window")
    b.scheduler.fire()
    b.exit("capture.region")
    #expect(b.presenter.visible?.content.name == "Window Capture")
    #expect(b.presenter.showCount == 1)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985DisabledControlsStillShowTheirTooltip() {
    let rig = Rig985(enabled: false)
    for id in ["capture.text", "capture.table", "capture.mado", "capture.more"] {
        #expect(!rig.button(id).isEnabled, "\(id)")
        rig.enter(id)
        rig.scheduler.fire()
        #expect(rig.presenter.visible?.content.name == english985[id], "\(id)")
        rig.exit(id)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985BarWithoutAWindowNeverShowsATooltip() {
    let rig = Rig985(inWindow: false)
    rig.bar.updateTrackingAreas()
    rig.enter("capture.region")
    rig.scheduler.fireIncludingCancelled()
    #expect(rig.presenter.showCount == 0)
    #expect(rig.presenter.visible == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue985ToolTipAndAccessibilityLabelsAreUnchangedAndNoNewKey(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let names = locale == "en" ? english985 : chinese985
    var requested: Set<String> = []
    let rig = Rig985(localize: { key in
        requested.insert(key)
        return catalog[key] ?? "<missing \(key)>"
    })
    for id in ids985 {
        let view = rig.control(id)
        #expect(view.toolTip == names[id], "\(locale) \(id)")
        #expect(view.accessibilityLabel() == names[id], "\(locale) \(id)")
        rig.enter(id)
        rig.scheduler.fire()
        rig.bar.hideTooltip()
        rig.exit(id)
        #expect(view.toolTip == names[id], "\(locale) \(id)")
        #expect(view.accessibilityLabel() == names[id], "\(locale) \(id)")
    }
    rig.bar.setShortcuts(["capture.region": "⌃⌥1"])
    #expect(rig.button("capture.region").toolTip == "\(names["capture.region"]!) ⌃⌥1")
    #expect(rig.button("capture.region").accessibilityLabel() == names["capture.region"])
    #expect(requested == Set(english985.values).union(["Quit Capture Bar"]))
    #expect(requested.allSatisfy { catalog[$0] != nil })
}

/// SplitMix64, seeded, so a failing sequence can be replayed from its seed and index.
private struct Issue985Random: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985PropertyControllerMatchesTheReferenceModelOverSeededSequences() {
    var random = Issue985Random(seed: 0x985_0010)
    for index in 0..<200 {
        let rig = Rig985()
        // The reference model: which control the pointer is on, whether a show is waiting, what is shown.
        var current: String?
        var pending = false
        var visible: Content?
        var shortcuts: [String: String] = [:]
        var tracking = false  // the bar menu is open (fix round 1, M1)
        func content(_ id: String) -> Content { Content(name: english985[id]!, shortcut: shortcuts[id]) }
        func hidden() {
            visible = nil
            pending = false
        }
        var log: [String] = []
        for _ in 0..<Int.random(in: 1...30, using: &random) {
            let id = ids985.randomElement(using: &random)!
            let button = buttonIDs985.randomElement(using: &random)!
            switch Int.random(in: 0..<9, using: &random) {
            case 0:
                log.append("enter \(id)")
                rig.enter(id)
                visible = nil
                pending = !tracking
                current = id
            case 1:
                log.append("exit \(id)")
                rig.exit(id)
                if id == current {
                    hidden()
                    current = nil
                }
            case 2, 3:
                let all = Bool.random(using: &random)
                log.append(all ? "fireIncludingCancelled" : "fire")
                if all { rig.scheduler.fireIncludingCancelled() } else { rig.scheduler.fire() }
                if pending, let current {
                    visible = content(current)
                    pending = false
                }
            case 4:
                log.append("press \(button)")
                rig.button(button).performClick(nil)
                hidden()
            case 5:
                log.append("grip")
                rig.gripDown()
                hidden()
            case 6:
                log.append(tracking ? "menu end" : "menu begin")
                if tracking { rig.closeBarMenu() } else {
                    rig.openBarMenu()
                    hidden()
                }
                tracking.toggle()
            case 7:
                log.append("hideTooltip")
                rig.bar.hideTooltip()
                hidden()
            default:
                var map: [String: String] = [:]
                for key in buttonIDs985 where Bool.random(using: &random) {
                    map[key] = ["⌃⌥1", "⌘⇧2", ""].randomElement(using: &random)!
                }
                log.append("setShortcuts \(map)")
                rig.bar.setShortcuts(map)
                shortcuts = map
                if visible != nil, let current { visible = content(current) }
            }
            let message = Comment(rawValue: "seed 0x985_0010 index \(index): \(log.joined(separator: ", "))")
            #expect(rig.presenter.visible?.content == visible, message)
            if let shown = rig.presenter.visible, let current {
                #expect(shown.origin == CaptureBarTooltip.origin(size: rig.presenter.size(for: shown.content),
                                                                 control: rig.screenRect(current), bar: rig.panel.frame,
                                                                 visibleFrames: rig.frames), message)
            }
            #expect(rig.scheduler.live.count <= 1, message)
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985DefaultSchedulerFiresOnceAfterItsDelayAndNeverAfterCancel()
    async throws {
    final class Count { var value = 0 }
    let fired = Count()
    let timer = CaptureBarTooltipController.defaultScheduler(0.2) { fired.value += 1 }
    #expect(fired.value == 0)
    var waited = 0
    while fired.value == 0, waited < 300 {
        try await Task.sleep(for: .milliseconds(10))
        waited += 1
    }
    #expect(fired.value == 1)
    try await Task.sleep(for: .milliseconds(600))
    #expect(fired.value == 1)
    _ = timer
    let cancelled = Count()
    let off = CaptureBarTooltipController.defaultScheduler(0.1) { cancelled.value += 1 }
    off.cancel()
    try await Task.sleep(for: .milliseconds(600))
    #expect(cancelled.value == 0)
}

// Review fix 1 (#985): a window drag by the bar's background, or by the grip when AppKit moves the window without
// sending mouseDown, gives no exit; the bar's window moving hides the tooltip and calls off a waiting one.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985MovingTheBarWindowHidesTheTooltip() {
    for name in [NSWindow.willMoveNotification, NSWindow.didMoveNotification] {
        let rig = Rig985()
        rig.enter("capture.grip")
        rig.scheduler.fire()
        #expect(rig.presenter.visible?.content.name == "Drag Capture Bar", "\(name.rawValue)")
        // Another window moving changes nothing.
        let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless],
                            backing: .buffered, defer: true)
        NotificationCenter.default.post(name: name, object: other)
        #expect(rig.presenter.visible?.content.name == "Drag Capture Bar", "\(name.rawValue)")
        NotificationCenter.default.post(name: name, object: rig.panel)
        #expect(rig.presenter.visible == nil, "\(name.rawValue)")
        // Waiting: called off, even if the timer had already fired its work.
        rig.exit("capture.grip")
        rig.enter("capture.region")
        NotificationCenter.default.post(name: name, object: rig.panel)
        rig.scheduler.fireIncludingCancelled()
        #expect(rig.presenter.visible == nil, "\(name.rawValue)")
        #expect(rig.presenter.showCount == 1, "\(name.rawValue)")
        // Moved into another window: that window's moves count, the old one's do not.
        rig.exit("capture.region")
        let host = NSPanel(contentRect: NSRect(x: 400, y: 700, width: 333, height: 40),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        host.contentView = rig.bar
        rig.enter("capture.region")
        rig.scheduler.fire()
        NotificationCenter.default.post(name: name, object: rig.panel)
        #expect(rig.presenter.visible?.content.name == "Region Capture", "\(name.rawValue): old window")
        NotificationCenter.default.post(name: name, object: host)
        #expect(rig.presenter.visible == nil, "\(name.rawValue): new window")
    }
}

// Coverage audit (#985): a press reaches the button's mouseDown even when the control is disabled and no action
// runs; the press alone hides the tooltip and calls off a waiting one. Right-click the same.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985PressingADisabledControlHidesTheTooltip() throws {
    for right in [false, true] {
        let rig = Rig985(enabled: false)
        let button = rig.button("capture.text")
        #expect(!button.isEnabled)
        rig.enter("capture.text")
        rig.scheduler.fire()
        #expect(rig.presenter.visible != nil, "right: \(right)")
        let c = button.frame
        let event = try #require(NSEvent.mouseEvent(with: right ? .rightMouseDown : .leftMouseDown,
                                                    location: NSPoint(x: c.midX, y: c.midY), modifierFlags: [],
                                                    timestamp: 0, windowNumber: rig.panel.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        if right { button.rightMouseDown(with: event) } else { button.mouseDown(with: event) }
        #expect(rig.presenter.visible == nil, "right: \(right)")
        rig.scheduler.fireIncludingCancelled()
        #expect(rig.presenter.visible == nil, "right: \(right)")
        #expect(rig.presenter.showCount == 1, "right: \(right)")
        #expect(rig.actions["capture.text"] == nil, "right: \(right)")
    }
}
