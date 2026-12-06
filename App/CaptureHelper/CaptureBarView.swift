import AppKit
import MadoMacUI

/// The expanded page 37 toolbar (#680; icon-only since #878, owner variant A 2026-11-24): every button shows only its
/// icon, and its name and shortcut are in the tooltip. Dragging its background or the grip moves the bar (#685).
@MainActor final class CaptureBarView: NSVisualEffectView {
    /// `shortcuts` maps a button id to its shortcut, shown after the name in the tooltip (capture-bar.html:111-115).
    init(localize: @escaping (String) -> String = { String(localized: String.LocalizationValue($0)) },
         captureAction: @escaping () -> Void,
         regionAction: @escaping () -> Void = {}, windowAction: @escaping () -> Void = {},
         recognizeAction: (() -> Void)? = nil, tableAction: (() -> Void)? = nil,
         collapseAction: (() -> Void)? = nil, madoAction: (() -> Void)? = nil,
         menuAction: ((CaptureStatusMenu.Action) -> Void)? = nil,
         showMenu: @escaping @MainActor (NSMenu, NSView) -> Void = { _, _ in },
         shortcuts: [String: String] = [:]) {
        self.captureAction = captureAction
        self.regionAction = regionAction
        self.windowAction = windowAction
        self.recognizeAction = recognizeAction
        self.tableAction = tableAction
        self.collapseAction = collapseAction
        self.madoAction = madoAction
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
        frame.size.width = x + 32 + 4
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

    override var mouseDownCanMoveWindow: Bool { true }

    /// Where a menu shown for `anchor` puts its top-left corner, in the anchor's coordinates.
    static func menuOrigin(below anchor: NSView) -> NSPoint { .zero }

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
        default: break
        }
    }
}

/// The drag handle: not a control, so a press on it moves the window.
@MainActor final class CaptureBarGrip: NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}
