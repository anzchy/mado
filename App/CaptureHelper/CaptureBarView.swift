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
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 40))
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
        grip.drag = gripDrag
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
        setShortcuts(shortcuts)
    }

    /// Re-labels the tooltips after a rebind, without rebuilding the bar. A button without a shortcut shows its name.
    func setShortcuts(_ shortcuts: [String: String]) {
        for case let button as NSButton in subviews {
            let id = button.accessibilityIdentifier()
            guard let name = names[id] else { continue }
            button.toolTip = shortcuts[id].map { "\(name) \($0)" } ?? name
        }
    }

    /// Hides the tooltip and calls off one about to show (#985): the bar collapses, or a Capture starts.
    func hideTooltip() {
        // stub (#985 WI-2)
    }

    override var mouseDownCanMoveWindow: Bool { true }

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
    /// Each button's name, by id: its tooltip before the shortcut and its accessibility label.
    private var names: [String: String] = [:]

    private func addButton(_ name: String, symbol: String, id: String, x: CGFloat, width: CGFloat, enabled: Bool) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular)) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(activate(_:)))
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
    static let defaultScheduler: CaptureBarTooltipScheduler = { _, _ in
        StubTimer()  // stub (#985 WI-2)
    }

    /// The visible frames of the displays, read at every show so a display change is followed.
    static func defaultVisibleFrames() -> [CGRect] {
        []  // stub (#985 WI-2)
    }

    private final class StubTimer: CaptureBarTooltipTimer {
        func cancel() {}
    }
}

/// The drag handle: not a control, so a press on it moves the window.
@MainActor final class CaptureBarGrip: NSImageView {
    /// Starts the window drag; tests inject a recorder (#985).
    var drag: @MainActor (NSWindow?, NSEvent) -> Void = { $0?.performDrag(with: $1) }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { drag(window, event) }
}
