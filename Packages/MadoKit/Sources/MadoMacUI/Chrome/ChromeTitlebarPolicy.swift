import AppKit

public final class ChromeDragStrip: NSView {
    let blocker = ChromeTitleBandBlocker()
    /// Reads a global default; tests inject the title-bar double-click setting through it.
    var titlebarDefault: (String) -> Any? = { UserDefaults.standard.object(forKey: $0) }
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        blocker.frame = bounds
        blocker.autoresizingMask = [.width, .height]
        addSubview(blocker)
    }
    required init?(coder: NSCoder) { nil }
    public override var mouseDownCanMoveWindow: Bool { true }
    /// An inactive window moves from its first press, as a title bar does.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// #1168: the strip moves the window itself, in every mode. It never accepts first responder, so a press keeps the
    /// canvas's or the search field's focus. In full screen its area is image, not a title bar: nothing window-level.
    public override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        guard event.clickCount == 2 else {
            if event.clickCount == 1 { window.performDrag(with: event) }
            return
        }
        // A title bar's double-click follows the system setting (Desktop & Dock › Double-click a window's title bar).
        // AppKit registers "Maximize" when the key is missing and ignores the legacy AppleMiniaturizeOnDoubleClick
        // (macOS 26.4); an unknown value zooms too, the long-standing default.
        switch titlebarDefault("AppleActionOnDoubleClick") as? String {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        case "Fill":
            // The screen's visible frame, not zoom's standard frame. A filled window stays filled, as AppKit's own
            // title-bar fill leaves it (macOS 26.4).
            guard let screen = window.screen else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: window.isVisible)
        default: window.performZoom(nil)
        }
    }
}

/// #1168: off-screen tests show that, under the title bar, AppKit leaves a band to the window server's drag unless a
/// view there handles mouse-downs, accepts first responder and cannot move the window. The viewer's canvas is such a
/// view and keeps the band in-app; the grid hides the canvas, so the band falls to the server's drag, and on device the
/// grid's strip did not move the window. That the server drag is the device cause is not yet shown on device. This view
/// keeps the band in-app in every mode. Presses pass through it to the strip (`hitTest` is nil), so it never takes
/// focus or a Tab stop.
final class ChromeTitleBandBlocker: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { false }
    override var canBecomeKeyView: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
}

public enum ChromeTitlebarPolicy {
    public static func trafficLightsVisible(isGridVisible: Bool, viewerVisible: Bool) -> Bool {
        isGridVisible || viewerVisible
    }
    public static func apply(to window: NSWindow, visible: Bool, fullScreen: Bool) {
        // Smallest wrapped layout: 206pt widest group + 16pt side margins, three 40pt rows.
        window.contentMinSize = NSSize(width: 238, height: 168)
        window.isMovableByWindowBackground = true
        // Restore native controls in full screen; the system controls their titlebar's reveal.
        let show = visible || fullScreen
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = !show
        }
        window.titleVisibility = show ? .visible : .hidden
    }
}
