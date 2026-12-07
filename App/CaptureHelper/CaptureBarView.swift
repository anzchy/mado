import AppKit
import MadoApplication
import MadoMacUI

/// The expanded page 37 toolbar (#680; icon-only since #878, owner variant A 2026-11-24): every button shows only its
/// icon, and its name and shortcut are in the tooltip. Dragging its background or the grip moves the bar (#685).
/// The 「…」 button at the right end and a right-click anywhere on the bar show the bar menu (#1012).
@MainActor final class CaptureBarView: NSVisualEffectView {
    /// `shortcuts` maps a button id to its shortcut, shown after the name in the tooltip (capture-bar.html:111-115).
    init(localize: @escaping (String) -> String = { String(localized: String.LocalizationValue($0)) },
         captureAction: @escaping () -> Void,
         regionAction: @escaping () -> Void = {}, windowAction: @escaping () -> Void = {},
         recognizeAction: (() -> Void)? = nil, tableAction: (() -> Void)? = nil,
         collapseAction: (() -> Void)? = nil, madoAction: (() -> Void)? = nil,
         menuAction: ((CaptureStatusMenu.Action) -> Void)? = nil,
         showMenu: @escaping @MainActor (NSMenu, NSView) -> Void = CaptureBarView.popUp,
         shortcuts: [String: String] = [:],
         tooltipPresenter: CaptureBarTooltipPresenting? = nil,
         tooltipScheduler: @escaping CaptureBarTooltipScheduler = CaptureBarTooltipController.defaultScheduler,
         visibleFrames: @escaping @MainActor () -> [CGRect] = CaptureBarTooltipController.defaultVisibleFrames,
         gripDrag: @escaping @MainActor (NSWindow?, NSEvent) -> Void = { $0?.performDrag(with: $1) }) {
        self.captureAction = captureAction
        self.regionAction = regionAction
        self.windowAction = windowAction
        self.recognizeAction = recognizeAction
        self.tableAction = tableAction
        self.collapseAction = collapseAction
        self.madoAction = madoAction
        self.menuAction = menuAction
        self.showMenu = showMenu
        barMenu = CaptureStatusMenu.bar(localize: localize)
        tooltip = CaptureBarTooltipController(presenter: tooltipPresenter ?? CaptureBarTooltipPanel(),
                                              scheduler: tooltipScheduler, visibleFrames: visibleFrames)
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 40))
        tooltip.content = { [weak self] id in self?.tooltipContent(id) }
        tooltip.anchor = { [weak self] id in self?.screenRect(of: id) }
        tooltip.bar = { [weak self] in self?.window?.frame }
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radii["popover"]!
        layer?.masksToBounds = true
        setAccessibilityIdentifier("capture.bar")
        // capture-bar.html:76-82: padding 4, gap 2; the grip and collapse are 32 wide, each action 34, the
        // separator 1 with 2 on each side.
        var x: CGFloat = 4
        let grip = CaptureBarGrip(frame: NSRect(x: x, y: 4, width: 32, height: 32))
        grip.image = NSImage(systemSymbolName: "circle.grid.2x3", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        grip.contentTintColor = DesignColor.textSecondary.nsColor
        grip.toolTip = localize("Drag Capture Bar")
        grip.setAccessibilityLabel(grip.toolTip)
        grip.setAccessibilityIdentifier("capture.grip")
        // A press on the grip starts a window drag: the tooltip goes first (#985).
        grip.drag = { [weak self] window, event in
            self?.hideTooltip()
            gripDrag(window, event)
        }
        names["capture.grip"] = grip.toolTip
        addSubview(grip)
        x += 34
        for (key, symbol, id, enabled) in [
            ("Region Capture", "camera.viewfinder", "capture.region", true),
            ("Window Capture", "macwindow", "capture.window", true),
            ("Full Screen Capture", "display", "capture.screen", true),
            ("Capture and Recognise Text", "text.viewfinder", "capture.text", recognizeAction != nil),
            ("Capture and Recognise Table", "tablecells", "capture.table", tableAction != nil)
        ] {
            addButton(localize(key), symbol: symbol, id: id, x: x, width: 34, enabled: enabled)
            x += 36
        }
        let divider = NSBox(frame: NSRect(x: x + 2, y: 10, width: 1, height: 20))
        divider.boxType = .separator
        addSubview(divider)
        x += 7
        addButton(localize("Open Mado"), symbol: "photo", id: "capture.mado", x: x, width: 34, enabled: madoAction != nil)
        x += 36
        addButton(localize("Collapse to Menu Bar"), symbol: "chevron.up", id: "capture.collapse", x: x, width: 32,
                  enabled: collapseAction != nil)
        x += 34
        // #1012 (owner on #984: 「B: visible … button」, width 「Accept ~333 pt」): not in capture-bar.html; it copies the
        // .action rule (34×32 after a gap of 2), so the bar grows by 36.
        addButton(localize("More"), symbol: "ellipsis", id: "capture.more", x: x, width: 34, enabled: menuAction != nil)
        frame.size.width = x + 34 + 4
        if menuAction != nil { attach(makeMenu(), to: self) }
        // A right-click shows the bar menu (#1012); a tooltip at its level would sit over it (#985).
        // While it tracks, a hover shows nothing; the next hover after it closes does (fix1 M1).
        if let menu {
            NotificationCenter.default.addObserver(self, selector: #selector(barMenuBegan(_:)),
                                                   name: NSMenu.didBeginTrackingNotification, object: menu)
            NotificationCenter.default.addObserver(self, selector: #selector(barMenuEnded(_:)),
                                                   name: NSMenu.didEndTrackingNotification, object: menu)
        }
        setShortcuts(shortcuts)
        installTooltipAreas()
    }

    /// Re-labels the tooltips after a rebind, without rebuilding the bar. A button without a shortcut shows its name.
    func setShortcuts(_ shortcuts: [String: String]) {
        for case let button as NSButton in subviews {
            let id = button.accessibilityIdentifier()
            guard let name = names[id] else { continue }
            button.toolTip = shortcuts[id].map { "\(name) \($0)" } ?? name
        }
        self.shortcuts = shortcuts
        tooltip.refresh()
    }

    /// Hides the tooltip and calls off one about to show (#985): the bar collapses, or a Capture starts.
    func hideTooltip() {
        tooltip.hide()
    }

    /// Called first by the helper's `startSelection` (#985 fix1 M6), which the bar's buttons, the global shortcuts
    /// and Mado's table request all reach: no selection starts with the tooltip on screen or about to show.
    static func selectionStarts(on bar: CaptureBarView?) {
        bar?.hideTooltip()
    }

    /// What draws this bar's tooltip.
    var tooltipPresenter: CaptureBarTooltipPresenting { tooltip.presenter }

    override var mouseDownCanMoveWindow: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installTooltipAreas()
    }

    /// Taken out of its window (the bar is removed): no tooltip stays behind.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hideTooltip()
        for name in Self.windowMoves {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
    }

    /// A drag by the bar's background, or by the grip without a mouseDown, moves the window with no exit: the
    /// window moving hides the tooltip (#985).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        for name in Self.windowMoves {
            NotificationCenter.default.addObserver(self, selector: #selector(windowMoves(_:)), name: name, object: window)
        }
    }

    private static let windowMoves = [NSWindow.willMoveNotification, NSWindow.didMoveNotification]

    @objc private func windowMoves(_ notification: Notification) {
        hideTooltip()
    }

    /// Where a menu shown for `anchor` puts its top-left corner, in the anchor's coordinates: its bottom-left corner
    /// (OQ-1). Near the bottom of the screen AppKit moves the menu up itself.
    static func menuOrigin(below anchor: NSView) -> NSPoint {
        NSPoint(x: anchor.bounds.minX, y: anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY)
    }

    /// Shows `menu` under `anchor` (the 「…」 button's click). A right-click shows the same menu at the pointer.
    static func popUp(_ menu: NSMenu, below anchor: NSView) {
        menu.popUp(positioning: nil, at: menuOrigin(below: anchor), in: anchor)
    }

    required init?(coder: NSCoder) { nil }

    private let captureAction: () -> Void
    private let regionAction: () -> Void
    private let windowAction: () -> Void
    /// 截图并识别文字 (#687); without it the button stays disabled.
    private let recognizeAction: (() -> Void)?
    /// 截图并识别表格 (#878); without it the button stays disabled.
    private let tableAction: (() -> Void)?
    private let collapseAction: (() -> Void)?
    private let madoAction: (() -> Void)?
    /// What the bar menu's items do (#1012); without it the bar has no menu and 「…」 stays disabled.
    private let menuAction: ((CaptureStatusMenu.Action) -> Void)?
    private let showMenu: @MainActor (NSMenu, NSView) -> Void
    private let barMenu: CaptureStatusMenu
    /// Each control's name, by id: its tooltip before the shortcut and its accessibility label.
    private var names: [String: String] = [:]
    /// Each button's shortcut by id, as last relabelled; the drawn tooltip reads it when it shows.
    private var shortcuts: [String: String] = [:]
    private let tooltip: CaptureBarTooltipController
    /// The owners of the tooltip tracking areas, one per control; a tracking area does not keep its owner.
    private var trackers: [CaptureBarTooltipTracker] = []

    /// One tracking area per control, over its frame, for as long as the bar exists, active while the helper is not.
    private func installTooltipAreas() {
        for area in trackingAreas {
            guard area.userInfo?["id"] is String else { continue }
            removeTrackingArea(area)
        }
        trackers = []
        for view in subviews {
            let id = view.accessibilityIdentifier()
            guard names[id] != nil else { continue }
            let tracker = CaptureBarTooltipTracker(id: id, controller: tooltip)
            trackers.append(tracker)
            addTrackingArea(NSTrackingArea(rect: view.frame, options: [.activeAlways, .mouseEnteredAndExited],
                                           owner: tracker, userInfo: ["id": id]))
        }
    }

    private func tooltipContent(_ id: String) -> CaptureBarTooltip.Content? {
        names[id].map { CaptureBarTooltip.Content(name: $0, shortcut: shortcuts[id]) }
    }

    /// The control's rectangle on screen; nil while the bar has no window.
    private func screenRect(of id: String) -> CGRect? {
        guard let window, let view = subviews.first(where: { $0.accessibilityIdentifier() == id }) else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    @objc private func barMenuBegan(_ notification: Notification) {
        tooltip.suspend()
    }

    @objc private func barMenuEnded(_ notification: Notification) {
        tooltip.resume()
    }

    private func addButton(_ name: String, symbol: String, id: String, x: CGFloat, width: CGFloat, enabled: Bool) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular)) ?? NSImage()
        let button = CaptureBarButton(image: image, target: self, action: #selector(activate(_:)))
        button.pressed = { [weak self] in self?.hideTooltip() }
        button.frame = NSRect(x: x, y: 4, width: width, height: 32)
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.contentTintColor = DesignColor.textPrimary.nsColor
        button.isEnabled = enabled
        button.toolTip = name
        button.setAccessibilityLabel(name)
        button.setAccessibilityIdentifier(id)
        names[id] = name
        addSubview(button)
    }

    @objc private func activate(_ sender: NSButton) {
        hideTooltip()  // before the action: a Capture or a menu must not find the tooltip on screen (#985)
        switch sender.accessibilityIdentifier() {
        case "capture.region": regionAction()
        case "capture.window": windowAction()
        case "capture.screen": captureAction()
        case "capture.text": recognizeAction?()
        case "capture.table": tableAction?()
        case "capture.collapse": collapseAction?()
        case "capture.mado": madoAction?()
        case "capture.more": if let menu { showMenu(menu, sender) }
        default: break
        }
    }

    /// The bar menu built from its model; no item has a key equivalent (OQ-3).
    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, entry) in barMenu.entries.enumerated() {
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

    /// A right-click shows the menu of the view under the pointer, so the bar and every view in it carry the same menu.
    private func attach(_ menu: NSMenu, to view: NSView) {
        view.menu = menu
        for child in view.subviews { attach(menu, to: child) }
    }

    @objc private func chose(_ sender: NSMenuItem) {
        guard barMenu.entries.indices.contains(sender.tag), case .item(_, let chosen) = barMenu.entries[sender.tag] else {
            return
        }
        menuAction?(chosen)
    }
}

/// A show waiting for its delay; `cancel()` calls it off (#985).
@MainActor protocol CaptureBarTooltipTimer: AnyObject {
    func cancel()
}

/// Runs `fire` once after `delay` seconds on the main actor, unless the returned timer is cancelled first.
typealias CaptureBarTooltipScheduler = @MainActor (_ delay: Double, _ fire: @escaping @MainActor () -> Void)
    -> CaptureBarTooltipTimer

/// What draws the tooltip (#985): its size for some content, and showing it at a screen origin or hiding it.
@MainActor protocol CaptureBarTooltipPresenting: AnyObject {
    func size(for content: CaptureBarTooltip.Content) -> CGSize
    func show(_ content: CaptureBarTooltip.Content, at origin: CGPoint)
    func hide()
}

/// The bar's self-drawn tooltip (#985, CAP-01): AppKit shows no `toolTip` in the bar's non-activating panel while
/// the helper is not active, which is always, so the bar draws its own.
@MainActor final class CaptureBarTooltipController {
    /// A main-actor task that sleeps for the delay; cancelling it stops the fire.
    static let defaultScheduler: CaptureBarTooltipScheduler = { delay, fire in
        TaskTimer(Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            fire()
        })
    }

    /// The visible frames of the displays, read at every show so a display change is followed.
    static func defaultVisibleFrames() -> [CGRect] {
        NSScreen.screens.map(\.visibleFrame)
    }

    private final class TaskTimer: CaptureBarTooltipTimer {
        private let task: Task<Void, Never>
        init(_ task: Task<Void, Never>) { self.task = task }
        func cancel() { task.cancel() }
    }

    /// The text of a control's tooltip; nil for an unknown id.
    var content: (String) -> CaptureBarTooltip.Content? = { _ in nil }
    /// The control's rectangle on screen; nil when it is not in a window.
    var anchor: (String) -> CGRect? = { _ in nil }
    /// The bar's window frame on screen: its display is the tooltip's (fix1 M2). Nil falls back to the control's.
    var bar: () -> CGRect? = { nil }

    let presenter: CaptureBarTooltipPresenting
    private let scheduler: CaptureBarTooltipScheduler
    private let visibleFrames: @MainActor () -> [CGRect]
    /// The control the pointer is on, from its enter to its exit.
    private var current: String?
    private var timer: CaptureBarTooltipTimer?
    /// Moves on with every hide, so a fire already on its way when it was cancelled shows nothing.
    private var generation = 0
    private var shown = false
    /// The bar menu is tracking: no tooltip shows or waits until it ends (fix1 M1).
    private var suspended = false

    init(presenter: CaptureBarTooltipPresenting, scheduler: @escaping CaptureBarTooltipScheduler,
         visibleFrames: @escaping @MainActor () -> [CGRect]) {
        self.presenter = presenter
        self.scheduler = scheduler
        self.visibleFrames = visibleFrames
    }

    /// The pointer came onto a control: any tooltip goes, and this control's shows after the delay.
    func entered(_ id: String) {
        hide()
        current = id
        guard !suspended else { return }
        let generation = generation
        timer = scheduler(CaptureBarTooltip.showDelay) { [weak self] in
            guard let self, self.generation == generation, self.current == id else { return }
            self.timer = nil
            self.show(id)
        }
    }

    /// The pointer left a control; a late exit from one it left before changes nothing.
    func exited(_ id: String) {
        guard id == current else { return }
        hide()
        current = nil
    }

    func hide() {
        generation += 1
        timer?.cancel()
        timer = nil
        guard shown else { return }
        shown = false
        presenter.hide()
    }

    /// The bar menu began tracking: the tooltip goes, and none shows until `resume()`.
    func suspend() {
        suspended = true
        hide()
    }

    /// The bar menu ended tracking: the next enter shows again; the control under the pointer waits for it.
    func resume() {
        suspended = false
    }

    /// The text changed (a shortcut was rebound or cleared): a shown tooltip shows the new text, at once.
    func refresh() {
        guard shown, let current else { return }
        show(current)
    }

    private func show(_ id: String) {
        guard let content = content(id), let control = anchor(id) else { return }
        let size = presenter.size(for: content)
        presenter.show(content, at: CaptureBarTooltip.origin(size: size, control: control, bar: bar() ?? control,
                                                             visibleFrames: visibleFrames()))
        shown = true
    }
}

/// The drawn tooltip (#985; state 37, capture-bar.html `.tooltip`): a borderless non-activating panel above the bar that
/// never takes key or main and lets the pointer through, so the app in front stays in front. Padding 3 × 8, radius
/// 4 (`inner`), the panel colour, 12 pt text; the shortcut follows the name 8 pt on, monospaced and muted (`kbd`).
@MainActor final class CaptureBarTooltipPanel: NSPanel, CaptureBarTooltipPresenting {
    private let nameLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .screenSaver
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]  // as the bar (CaptureHelperMain)
        if #available(macOS 26, *) { collectionBehavior.insert(.canJoinAllApplications) }
        let background = CaptureBarTooltipBackground()
        background.setAccessibilityElement(false)
        for (label, id, font, color) in [
            (nameLabel, "capture.tooltip.name", DesignMetrics.font("uiSmall"), DesignColor.textPrimary),
            (shortcutLabel, "capture.tooltip.shortcut", DesignMetrics.font("uiSmall", monospaced: true),
             DesignColor.textSecondary)
        ] {
            label.identifier = NSUserInterfaceItemIdentifier(id)
            label.font = font
            label.textColor = color.nsColor
            label.setAccessibilityElement(false)
            background.addSubview(label)
        }
        contentView = background
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func size(for content: CaptureBarTooltip.Content) -> CGSize {
        let name = Self.measure(content.name, nameLabel.font)
        guard let shortcut = content.shortcut else {
            return CGSize(width: Self.padding.width * 2 + name.width, height: Self.padding.height * 2 + name.height)
        }
        let keys = Self.measure(shortcut, shortcutLabel.font)
        return CGSize(width: Self.padding.width * 3 + name.width + keys.width,
                      height: Self.padding.height * 2 + max(name.height, keys.height))
    }

    func show(_ content: CaptureBarTooltip.Content, at origin: CGPoint) {
        prepare(content, at: origin)
        orderFrontRegardless()  // never key, never activating the helper
    }

    func hide() {
        orderOut(nil)
    }

    /// Lays the tooltip out and moves it, without putting it on screen.
    func prepare(_ content: CaptureBarTooltip.Content, at origin: CGPoint) {
        let size = size(for: content)
        let line = size.height - Self.padding.height * 2
        let name = Self.measure(content.name, nameLabel.font)
        nameLabel.stringValue = content.name
        nameLabel.frame = NSRect(x: Self.padding.width, y: Self.padding.height + (line - name.height) / 2,
                                 width: name.width, height: name.height)
        shortcutLabel.isHidden = content.shortcut == nil
        shortcutLabel.stringValue = content.shortcut ?? ""
        if let shortcut = content.shortcut {
            let keys = Self.measure(shortcut, shortcutLabel.font)
            shortcutLabel.frame = NSRect(x: nameLabel.frame.maxX + Self.padding.width,
                                         y: Self.padding.height + (line - keys.height) / 2,
                                         width: keys.width, height: keys.height)
        }
        setFrame(NSRect(origin: origin, size: size), display: false)
    }

    /// capture-bar.html `.tooltip`: `padding: 3px 8px`; the `kbd` margin is the same 8.
    static let padding = CGSize(width: 8, height: 3)

    private static func measure(_ text: String, _ font: NSFont?) -> CGSize {
        let label = NSTextField(labelWithString: text)
        label.font = font
        let size = label.fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

/// The tooltip's rounded panel-coloured background, redrawn in the current light or dark appearance.
@MainActor final class CaptureBarTooltipBackground: NSView {
    let fill = DesignColor.popoverBackground.nsColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = CGFloat(DesignMetrics.radii["inner"]!)
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
    }
}

/// Receives one control's enter and exit (#985); the tracking area names it as its owner.
@MainActor final class CaptureBarTooltipTracker: NSResponder {
    let id: String
    private weak var controller: CaptureBarTooltipController?

    init(id: String, controller: CaptureBarTooltipController) {
        self.id = id
        self.controller = controller
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { controller?.entered(id) }
    override func mouseExited(with event: NSEvent) { controller?.exited(id) }
}

/// A bar button: a press hides the tooltip before AppKit tracks the click (#985).
@MainActor final class CaptureBarButton: NSButton {
    var pressed: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        pressed?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        pressed?()
        super.rightMouseDown(with: event)
    }
}

/// The drag handle: not a control, so a press on it moves the window.
@MainActor final class CaptureBarGrip: NSImageView {
    /// Starts the window drag; tests inject a recorder (#985).
    var drag: @MainActor (NSWindow?, NSEvent) -> Void = { $0?.performDrag(with: $1) }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { drag(window, event) }
}
