import AppKit
import Testing
import MadoApplication

// #1012 (spec #1010, grilling on #984): the expanded Capture Bar gets a right-click menu and a visible 「…」 button that
// opens the same menu (owner: 「Icon: Show bar, Open Mado, Quit; bar: Collapse, Open Mado, Quit」, 「B: visible …
// button」, strings 「Approve as drafted」, width 「Accept ~333 pt」 2026-12-05).
//
// Design: state 37 (`capture-bar.html`, tree 53821190…) has no 「…」 button; it copies the rule of every `.action`
// there (capture-bar.html:76-82: 34×32, gap 2, padding 4), so the bar is 297 + 2 + 34 = 333 × 40 in every language.

private func panel1012() -> NSPanel {
    NSPanel(contentRect: NSRect(x: 0, y: 0, width: 333, height: 40), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
}

@MainActor private final class Shown {
    var menus: [(menu: NSMenu, anchor: NSView)] = []
}

@MainActor private func bar1012(localize: @escaping (String) -> String = { $0 },
                                recognize: Bool = true, table: Bool = true,
                                menuAction: ((CaptureStatusMenu.Action) -> Void)? = { _ in },
                                shown: Shown = Shown()) -> CaptureBarView {
    CaptureBarView(localize: localize, captureAction: {}, recognizeAction: recognize ? {} : nil,
                   tableAction: table ? {} : nil, collapseAction: {}, madoAction: {}, menuAction: menuAction,
                   showMenu: { menu, anchor in shown.menus.append((menu, anchor)) })
}

@MainActor private func view1012(_ id: String, in bar: CaptureBarView) throws -> NSView {
    try #require(bar.subviews.first { $0.accessibilityIdentifier() == id }, "no \(id)")
}

@MainActor private func rightClick(at point: NSPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

@MainActor private func titles(_ menu: NSMenu?) -> [String]? {
    menu?.items.map { $0.isSeparatorItem ? "-" : $0.title }
}

// AC-1: the bar menu is a value, not built inline: items, order, labels and the separator before Quit, in both languages.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012BarMenuItemsOrderAndLabelsInBothLanguages() throws {
    let expected: [String: [String]] = ["en": ["Collapse to Menu Bar", "Open Mado", "Quit Capture Bar"],
                                        "zh-Hans": ["收起到菜单栏", "打开 Mado", "退出截图工具条"]]
    for locale in ["en", "zh-Hans"] {
        let catalog = try captureCatalog(locale)
        let labels = try #require(expected[locale])
        let menu = CaptureStatusMenu.bar { catalog[$0] ?? "<missing \($0)>" }
        #expect(menu.entries == [.item(labels[0], .collapse), .item(labels[1], .openMado), .separator,
                                 .item(labels[2], .quit)], "\(locale)")
        // The collapsed icon's menu is unchanged (#1011).
        #expect(CaptureStatusMenu.make { catalog[$0] ?? "" }.entries.first == .item(
            locale == "en" ? "Show Capture Bar" : "显示截图工具条", .show))
        // The bar shows the same menu, built from the model, with no key equivalents (OQ-3: no new shortcut).
        let bar = bar1012(localize: { catalog[$0] ?? "<missing \($0)>" })
        #expect(titles(bar.menu) == [labels[0], labels[1], "-", labels[2]], "\(locale)")
        #expect(bar.menu?.items.allSatisfy { $0.keyEquivalent.isEmpty && ($0.isSeparatorItem || $0.isEnabled) } == true)
    }
}

// AC-2, AC-4: the 「…」 button at the right end, 34×32 after a 2 pt gap, icon-only, named 更多 / More; the bar is 333×40
// in English and zh-Hans and every other control keeps its metrics.
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue1012MoreButtonIs34By32AtTheRightEnd(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let bar = bar1012(localize: { catalog[$0] ?? "<missing \($0)>" })
    let more = try #require(try view1012("capture.more", in: bar) as? NSButton)
    let collapse = try view1012("capture.collapse", in: bar)
    #expect(more.frame == NSRect(x: collapse.frame.maxX + 2, y: 4, width: 34, height: 32))
    #expect(more.frame == NSRect(x: 295, y: 4, width: 34, height: 32))
    #expect(bar.frame.maxX - more.frame.maxX == 4)
    let name = try #require(catalog["More"])
    #expect(name == (locale == "en" ? "More" : "更多"))
    #expect(more.toolTip == name)
    #expect(more.accessibilityLabel() == name)
    #expect(more.title.isEmpty && more.imagePosition == .imageOnly && more.image != nil)
    #expect(more.isEnabled)
    // The tooltip stays the name after a shortcut relabel: the button has no shortcut.
    bar.setShortcuts(["capture.region": "⌃⌥1"])
    #expect(more.toolTip == name)
    let ordered = bar.subviews.sorted { $0.frame.minX < $1.frame.minX }.map { $0.accessibilityIdentifier() }
        .filter { !$0.isEmpty }
    #expect(ordered.last == "capture.more")
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue1012BarMetricsKeepPaddingGapAndAddOneButton(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let bar = bar1012(localize: { catalog[$0] ?? "<missing \($0)>" })
    #expect(bar.frame.size == CGSize(width: 333, height: 40))
    // Derived, not chosen: 297 (#878) + gap 2 + one 34 action.
    #expect(bar.frame.width == CGFloat(297 + 2 + 34))
    let expected: [(String, NSRect)] = [
        ("capture.grip", NSRect(x: 4, y: 4, width: 32, height: 32)),
        ("capture.region", NSRect(x: 38, y: 4, width: 34, height: 32)),
        ("capture.window", NSRect(x: 74, y: 4, width: 34, height: 32)),
        ("capture.screen", NSRect(x: 110, y: 4, width: 34, height: 32)),
        ("capture.text", NSRect(x: 146, y: 4, width: 34, height: 32)),
        ("capture.table", NSRect(x: 182, y: 4, width: 34, height: 32)),
        ("capture.mado", NSRect(x: 225, y: 4, width: 34, height: 32)),
        ("capture.collapse", NSRect(x: 261, y: 4, width: 32, height: 32)),
        ("capture.more", NSRect(x: 295, y: 4, width: 34, height: 32))
    ]
    for (id, frame) in expected {
        let view = try view1012(id, in: bar)
        #expect(view.frame == frame, "\(id) \(locale)")
        // No control is clipped by the bar.
        #expect(bar.bounds.contains(view.frame), "\(id) \(locale)")
    }
    let ids = bar.subviews.map { $0.accessibilityIdentifier() }.filter { !$0.isEmpty }
    #expect(ids.count == expected.count)
}

// AC-2 and interaction row "Click …": a click shows the bar menu under the 「…」 button.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012MoreButtonClickShowsTheBarMenuUnderIt() throws {
    let shown = Shown()
    let bar = bar1012(shown: shown)
    let more = try #require(try view1012("capture.more", in: bar) as? NSButton)
    more.performClick(nil)
    try #require(shown.menus.count == 1)
    #expect(shown.menus[0].anchor === more)
    #expect(titles(shown.menus[0].menu) == ["Collapse to Menu Bar", "Open Mado", "-", "Quit Capture Bar"])
    #expect(shown.menus[0].menu === bar.menu)
    // OQ-1: the menu's top-left is at the button's bottom-left edge.
    let origin = more.convert(CaptureBarView.menuOrigin(below: more), to: bar)
    #expect(origin.x == more.frame.minX)
    #expect(origin.y <= more.frame.minY)
    // A second click shows it again; nothing is chosen by showing it (Esc / click away changes nothing).
    var chosen: [CaptureStatusMenu.Action] = []
    let again = bar1012(menuAction: { chosen.append($0) }, shown: shown)
    try #require(try view1012("capture.more", in: again) as? NSButton).performClick(nil)
    #expect(shown.menus.count == 2)
    #expect(chosen.isEmpty)
}

// Interaction rows "Right-click" and "Disabled actions": right-click on the background and on every control offers the
// same menu, also with Recognise Text / Table unavailable; those buttons stay disabled.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012RightClickAnywhereOnTheBarOffersTheSameMenu() throws {
    for (recognize, table) in [(true, true), (false, false)] {
        let bar = bar1012(recognize: recognize, table: table)
        let menu = try #require(bar.menu)
        #expect(titles(menu) == ["Collapse to Menu Bar", "Open Mado", "-", "Quit Capture Bar"])
        // Every point along the bar: padding, gaps, the separator, the grip and each button.
        for x in stride(from: CGFloat(1), to: bar.frame.width, by: 1) {
            let point = NSPoint(x: x, y: 20)
            let target = try #require(bar.hitTest(point), "x=\(x)")
            #expect(target.menu(for: try rightClick(at: point)) === menu, "x=\(x) \(target)")
        }
        for (x, y) in [(CGFloat(2), CGFloat(2)), (166, 38)] {
            let target = try #require(bar.hitTest(NSPoint(x: x, y: y)))
            #expect(target.menu(for: try rightClick(at: NSPoint(x: x, y: y))) === menu)
        }
        #expect(try #require(try view1012("capture.text", in: bar) as? NSButton).isEnabled == recognize)
        #expect(try #require(try view1012("capture.table", in: bar) as? NSButton).isEnabled == table)
        #expect(titles(bar.menu) == ["Collapse to Menu Bar", "Open Mado", "-", "Quit Capture Bar"])
    }
}

// Each item calls the bar's menu action once with its own action and nothing else.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012BarMenuItemsCallTheirActionOnce() throws {
    var chosen: [CaptureStatusMenu.Action] = []
    let bar = bar1012(menuAction: { chosen.append($0) })
    let menu = try #require(bar.menu)
    menu.performActionForItem(at: 3)
    menu.performActionForItem(at: 1)
    menu.performActionForItem(at: 0)
    #expect(chosen == [.quit, .openMado, .collapse])
    // Without a menu action the bar has no menu and the 「…」 button is disabled, as the other buttons are.
    let none = bar1012(menuAction: nil)
    #expect(none.menu == nil)
    #expect(!(try #require(try view1012("capture.more", in: none) as? NSButton)).isEnabled)
}

@MainActor private final class BarFixture {
    let panel = panel1012()
    var items: [(menu: CaptureStatusMenu, perform: (CaptureStatusMenu.Action) -> Void)] = []
    var opened = 0
    var quits = 0
    var log: [String] = []
    private(set) var controller: CaptureBarCollapseController!
    private(set) var bar: CaptureBarView!

    init() {
        controller = CaptureBarCollapseController(
            bar: panel, localize: { $0 },
            makeStatusItem: { [unowned self] _, _, menu, perform in
                items.append((menu, perform))
                return BarStatusItem()
            },
            openMado: { [unowned self] in opened += 1; log.append("open-mado") },
            quit: { [unowned self] in quits += 1; log.append("quit") },
            iconPoll: .milliseconds(1), iconSettle: .zero, sleep: { _ in await Task.yield() }, iconNeverLeft: {})
        bar = CaptureBarView(localize: { $0 }, captureAction: {}, collapseAction: {}, madoAction: {},
                             menuAction: { [unowned self] in controller.perform($0) }, showMenu: { _, _ in })
        panel.contentView = bar
        panel.orderFrontRegardless()
    }

    func choose(_ title: String) throws {
        let menu = try #require(bar.menu)
        let index = try #require(menu.items.firstIndex { $0.title == title }, "no \(title)")
        menu.performActionForItem(at: index)
    }
}

@MainActor private final class BarStatusItem: CaptureStatusItemHandle {
    func remove() {}
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { false }
}

// AC-3, interaction rows "Collapse from menu" and "Open Mado": the bar menu reaches the controller's existing paths.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012BarMenuRoutesCollapseAndOpenMadoThroughTheController() throws {
    let fixture = BarFixture()
    defer { fixture.panel.orderOut(nil) }
    try fixture.choose("Open Mado")
    #expect(fixture.opened == 1)
    #expect(fixture.panel.isVisible && !fixture.controller.isCollapsed)
    #expect(fixture.quits == 0 && fixture.items.isEmpty)

    try fixture.choose("Collapse to Menu Bar")
    #expect(fixture.controller.isCollapsed)
    #expect(!fixture.panel.isVisible)
    #expect(fixture.items.count == 1)
    #expect(fixture.opened == 1 && fixture.quits == 0)
    // The collapsed icon still offers its own menu (#1011), whose Show brings the bar back.
    fixture.items[0].perform(.show)
    #expect(!fixture.controller.isCollapsed && fixture.panel.isVisible)
}

// AC-3: Quit from the bar is #1011's quit path, once; with an admitted Capture in flight it waits for it to end.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012BarMenuQuitIsTheControllersQuitAndWaitsForACapture() async throws {
    let idle = BarFixture()
    defer { idle.panel.orderOut(nil) }
    try idle.choose("Quit Capture Bar")
    try idle.choose("Quit Capture Bar")
    #expect(idle.quits == 1)
    #expect(idle.controller.admitCapture() == nil)
    #expect(!idle.controller.acceptsCaptures)

    let busy = BarFixture()
    defer { busy.panel.orderOut(nil) }
    let admission = try #require(busy.controller.admitCapture())
    try busy.choose("Quit Capture Bar")
    #expect(busy.quits == 0)
    await busy.controller.whileCapturing(admission) { busy.log.append("capture") }
    #expect(busy.quits == 1)
    #expect(busy.log == ["capture", "quit"])
}

// Interaction rows "Drag the bar" and "Keyboard": the 「…」 button is a control like the others, so a press on it
// does not move the bar (the grip and the background still do), and pressing it from the keyboard (Space / Return
// perform its click) shows the same menu.
@MainActor @Test(.timeLimit(.minutes(3))) func issue1012MoreButtonDoesNotDragAndOpensFromTheKeyboard() throws {
    let shown = Shown()
    let bar = bar1012(shown: shown)
    let more = try #require(try view1012("capture.more", in: bar) as? NSButton)
    let region = try #require(try view1012("capture.region", in: bar) as? NSButton)
    #expect(!more.mouseDownCanMoveWindow)
    #expect(more.mouseDownCanMoveWindow == region.mouseDownCanMoveWindow)
    #expect(try view1012("capture.grip", in: bar).mouseDownCanMoveWindow)
    #expect(bar.mouseDownCanMoveWindow)
    #expect(more.acceptsFirstResponder == region.acceptsFirstResponder)
    #expect(more.keyEquivalent.isEmpty)
    more.performClick(nil)
    #expect(shown.menus.count == 1)
    #expect(shown.menus.first?.anchor === more)
}

// Interaction row "Placement": the helper sizes its panel from the bar, so a bar saved at a screen edge is clamped
// on screen with the new 333 width (the clamp itself is width-agnostic, Issue685CaptureBarPlacementTests).
private actor EdgeLayout: CaptureBarLayoutPort {
    func origin(forArrangement key: String) -> CGPoint? { CGPoint(x: 1300, y: 860) }
    func setOrigin(_ origin: CGPoint, forArrangement key: String) {}
    func isCollapsed() -> Bool { false }
    func setCollapsed(_ collapsed: Bool) {}
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1012BarAtAScreenEdgeIsClampedWithTheNewWidth() async {
    let bar = bar1012()
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: bar.frame.width, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    defer { panel.orderOut(nil) }
    panel.contentView = bar
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    await CaptureBarLaunchLayout.restore(panel: panel, layout: EdgeLayout(), collapse: nil, arrangement: "A",
                                         visibleFrames: [visible], pointerVisibleFrame: visible)
    #expect(panel.frame == NSRect(x: 1440 - 333, y: 875 - 40, width: 333, height: 40))
    #expect(visible.contains(panel.frame))
}
