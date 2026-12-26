import AppKit

/// #1221: the accessibility display settings the Result HUD and the strip's spinner follow.
public struct AnnotateDisplayOptions: Equatable, Sendable {
    public var reduceMotion: Bool
    public var reduceTransparency: Bool
    public var increaseContrast: Bool
    public init(reduceMotion: Bool = false, reduceTransparency: Bool = false, increaseContrast: Bool = false) {
        self.reduceMotion = reduceMotion; self.reduceTransparency = reduceTransparency; self.increaseContrast = increaseContrast
    }
    @MainActor public static var system: Self {
        let workspace = NSWorkspace.shared
        return Self(reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
                    reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                    increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }
}

/// #1221 (P7-11, EDIT-07, EDIT-08): page 39's Result HUD (annotate.html:166-184, `?hud=copied`), centred in the image
/// area: the superview minus the strip's 64 pt on the right, with 16 pt margins. 72% `--color-panel` over the platform
/// blur, `--radius-popover`, `--shadow-soft`; opaque with no blur under Reduce Transparency, and opaque with a 1 pt
/// `--color-control-border` under Increase Contrast. It takes no clicks and never the focus, so Esc and every key act as
/// without it. It only fades (`--motion-duration-fast`), with or without Reduce Motion. The kind names its lifetime; the
/// window counts it and removes the HUD. #1222 adds the 存储 kind (AnnotateResultHUD+Saved.swift).
@MainActor public final class AnnotateResultHUD: NSView {
    public enum Kind: Equatable, Sendable {
        case copied
        /// #1222: 「✓ 已存储为」, the written name and 在访达中显示.
        case saved
        /// Header note of annotate.html: 已拷贝 stays 1.2 s and 存储 3 s, counted from the successful write.
        public var lifetime: TimeInterval {
            switch self {
            case .copied: 1.2
            case .saved: 3
            }
        }
    }

    /// #1222: where the HUD is centred: Annotate Mode's image area (without the strip) or the viewer's.
    public enum Placement: Equatable, Sendable {
        case annotate, viewer
    }
    public var placement: Placement = .annotate { didSet { if placement != oldValue { dock() } } }
    /// #1222 r1b: the area the image is shown in (the viewer's canvas beside its sidebar and the Inspector), in the
    /// superview's coordinates. The HUD centres and fits in it instead of the whole superview; nil is the whole superview.
    public var imageArea: CGRect? { didSet { if imageArea != oldValue { dock() } } }
    /// #1222: the name written (the saved kind).
    public let fileName: String?
    /// #1222: 在访达中显示, by click or key.
    public var onReveal: (() -> Void)?
    /// #1222: the hold changed (a real pointer move inside, or the button's focus).
    public var onHoldChange: ((Bool) -> Void)?
    public internal(set) var isHeld = false
    public var nameField: NSTextField? { name }
    public var finderButton: NSButton? { button }
    /// `.result-hud` max-width.
    public static let maxWidth: CGFloat = 360
    let name: NSTextField?
    let button: AnnotateHUDButton?
    var pointerInside = false { didSet { if pointerInside != oldValue { refreshHold() } } }
    var buttonFocused = false { didSet { if buttonFocused != oldValue { refreshHold() } } }
    private var responderObservation: NSKeyValueObservation?

    /// `.result-hud[data-kind="copied"]` width and height.
    public static let side: CGFloat = 148
    /// `--motion-duration-fast`.
    public static var fadeDuration: TimeInterval { 0.15 }
    /// `.result-hud` inset 16px 80px 16px 16px.
    static let margin: CGFloat = 16, trailing: CGFloat = 80, stripReserve: CGFloat = 64
    static let checkSide: CGFloat = 44, gap: CGFloat = 8, radius: CGFloat = 10

    public let kind: Kind
    public let title: String
    /// The display settings; tests inject them. Re-read when the system posts a change.
    public var displayOptions: () -> AnnotateDisplayOptions = { .system } { didSet { refreshLook() } }
    /// VoiceOver's announcement, once per HUD; the window replaces it.
    public var announce: (String) -> Void = { message in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// The last fade's duration; tests read it, as the fade itself runs in the window server.
    private(set) var lastFadeDuration: TimeInterval?

    let blur = NSVisualEffectView()
    let tint = TintView()
    let check = CheckView()
    let label: NSTextField
    private var announced = false

    /// The saved kind's button title (「在访达中显示」); the App passes its catalog's.
    public let finderTitle: String

    public init(kind: Kind, title: String? = nil, fileName: String? = nil, finderTitle: String? = nil) {
        self.kind = kind
        self.fileName = fileName
        self.finderTitle = finderTitle ?? String(localized: "Show in Finder")
        self.title = title ?? (kind == .saved ? String(localized: "Saved as") : String(localized: "Copied"))
        label = NSTextField(labelWithString: self.title)
        name = kind == .saved ? Self.makeNameField(fileName ?? "") : nil
        button = kind == .saved ? AnnotateHUDButton(title: self.finderTitle) : nil
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.masksToBounds = false
        blur.material = .popover
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = Self.radius
        blur.layer?.masksToBounds = true
        tint.radius = Self.radius
        check.identifier = NSUserInterfaceItemIdentifier("annotate.hud.check")
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.textColor = DesignColor.textPrimary.nsColor
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.refusesFirstResponder = true
        label.identifier = NSUserInterfaceItemIdentifier("annotate.hud.title")
        for view in [blur, tint, check, label] as [NSView] { addSubview(view) }
        // role=status, aria-label = the title; the parts are not read on their own.
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(self.title)
        setAccessibilityIdentifier("annotate.result-hud")
        for view in [blur, tint, check, label] as [NSView] { view.setAccessibilityElement(false) }
        if let name, let button {
            // The saved kind: a group named 「已存储为 <name>」 holding its one button; the name is the tooltip.
            addSubview(name)
            addSubview(button)
            name.setAccessibilityElement(false)
            button.target = self
            button.action = #selector(revealClicked)
            setAccessibilityRole(.group)
            setAccessibilityLabel(savedSentence)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways,
                                                                  .inVisibleRect], owner: self))
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        layoutContent()
        refreshLook()
    }
    required init?(coder: NSCoder) { nil }

    /// The HUD's frame in a top-left container of `size`: centred in the image area; never into the strip's 64 pt.
    public static func frame(in size: CGSize) -> CGRect {
        let areaWidth = size.width - margin - trailing, areaHeight = size.height - 2 * margin
        let centredX = margin + (areaWidth - side) / 2
        let x = max(0, min(centredX, size.width - stripReserve - side))
        let y = max(0, margin + (areaHeight - side) / 2)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Shows the HUD (fading in when `animated`) and announces the title once.
    public func present(animated: Bool) {
        dock()
        if animated {
            alphaValue = 0
            fade(to: 1, completion: nil)
        } else {
            alphaValue = 1
        }
        guard !announced else { return }
        announced = true
        announce(kind == .saved ? savedSentence : title)
    }

    /// Removes the HUD, after fading out when `animated`.
    public func dismiss(animated: Bool) {
        guard animated, superview != nil else { removeFromSuperview(); return }
        fade(to: 0) { [weak self] in self?.removeFromSuperview() }
    }

    private func fade(to alpha: CGFloat, completion: (@MainActor () -> Void)?) {
        lastFadeDuration = Self.fadeDuration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            animator().alphaValue = alpha
        }, completionHandler: completion.map { done in { MainActor.assumeIsolated { done() } } })
    }

    // MARK: Look

    var showsBlur: Bool { !blur.isHidden }
    var tintAlpha: CGFloat { tint.alpha }
    var borderWidth: CGFloat { tint.borderWidth }
    public var titleField: NSTextField? { label }

    @objc private func displayOptionsChanged() { refreshLook() }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshLook()
    }

    private func refreshLook() {
        let options = displayOptions()
        let opaque = options.reduceTransparency || options.increaseContrast
        blur.isHidden = opaque
        tint.alpha = opaque ? 1 : 0.72
        tint.borderWidth = options.increaseContrast ? 1 : 0
        tint.needsDisplay = true
        check.needsDisplay = true
        // --shadow-soft: a 0.5 pt ring of --color-text (12% light, 16% dark) and 0 8 24 (--color-text 8% light, black 45%
        // dark).
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let text = DesignColor.textPrimary.nsColor
            layer?.shadowColor = (dark ? NSColor.black : text).cgColor
            tint.ring = text.withAlphaComponent(dark ? 0.16 : 0.12)
            label.textColor = DesignColor.textPrimary.nsColor
            name?.textColor = DesignColor.textPrimary.nsColor
        }
        button?.increaseContrast = options.increaseContrast
        button?.needsDisplay = true
        layer?.shadowOpacity = dark ? 0.45 : 0.08
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -8)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
    }

    // MARK: Layout

    /// #1222: the saved kind lays out top-down.
    public override var isFlipped: Bool { kind == .saved }

    /// ✓ 44×44, gap 8, the title; the pair centred in the square.
    private func layoutContent() {
        guard kind == .copied else { return }
        blur.frame = bounds
        tint.frame = bounds
        let titleHeight = ceil(label.intrinsicContentSize.height)
        let total = Self.checkSide + Self.gap + titleHeight
        let top = ((bounds.height - total) / 2).rounded()
        // Not flipped: y counts from the bottom.
        let checkY = bounds.height - top - Self.checkSide
        check.frame = NSRect(x: ((bounds.width - Self.checkSide) / 2).rounded(), y: checkY,
                             width: Self.checkSide, height: Self.checkSide)
        label.frame = NSRect(x: 0, y: checkY - Self.gap - titleHeight, width: bounds.width, height: titleHeight)
    }

    // MARK: Pointer and focus

    /// 已拷贝: pointer-events: none (the parts below are never asked, as the HUD answers for them). 存储 (OQ-3): its
    /// whole frame takes the pointer; the button answers inside its own frame, the HUD everywhere else.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard kind == .saved, !isHiddenOrHasHiddenAncestor else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return nil }
        if let button, button.frame.contains(local) { return button }
        return self
    }
    /// A click beside the button does nothing and reaches nothing below.
    public override func mouseDown(with event: NSEvent) {}
    public override func mouseUp(with event: NSEvent) {}
    public override func mouseDragged(with event: NSEvent) {}
    public override func rightMouseDown(with event: NSEvent) {}
    public override func otherMouseDown(with event: NSEvent) {}

    /// Only a real pointer move inside holds it; a HUD shown under a resting pointer gets an enter, not a move. Only the
    /// saved kind has the tracking area that sends these.
    public override func mouseMoved(with event: NSEvent) {
        guard kind == .saved else { return }
        pointerInside = bounds.contains(convert(event.locationInWindow, from: nil))
    }
    public override func mouseExited(with event: NSEvent) {
        guard kind == .saved else { return }
        pointerInside = false
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation?.invalidate()
        responderObservation = nil
        guard kind == .saved, let window else { buttonFocused = false; return }
        responderObservation = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshFocus() }
        }
    }
    public override var acceptsFirstResponder: Bool { false }
    /// makeFirstResponder does not ask acceptsFirstResponder; the HUD refuses there too.
    public override func becomeFirstResponder() -> Bool { false }

    // MARK: Docking

    public override func viewWillMove(toSuperview newSuperview: NSView?) {
        if let superview { NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: superview) }
        super.viewWillMove(toSuperview: newSuperview)
    }
    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let superview else { return }
        superview.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(superviewFrameChanged),
                                               name: NSView.frameDidChangeNotification, object: superview)
        dock()
    }
    @objc private func superviewFrameChanged() { dock() }

    func dock() {
        guard let superview else { return }
        if kind == .saved {
            let container = imageArea?.size ?? superview.bounds.size
            let size = layoutSaved(container: container)
            var placed = Self.frame(in: container, content: size, placement: placement)
            if let area = imageArea {
                // The area's top-left corner in the superview's top-left points.
                placed.origin.x += area.minX
                placed.origin.y += superview.isFlipped ? area.minY : superview.bounds.height - area.maxY
            }
            if !superview.isFlipped { placed.origin.y = superview.bounds.height - placed.maxY }
            if frame != placed { frame = placed }
            blur.frame = bounds
            tint.frame = bounds
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
            return
        }
        var placed = Self.frame(in: superview.bounds.size)
        if !superview.isFlipped { placed.origin.y = superview.bounds.height - placed.maxY }
        if frame != placed { frame = placed }
    }

    // MARK: Parts

    /// The tint over the blur, with the Increase Contrast border and the --shadow-soft ring.
    final class TintView: NSView {
        var radius: CGFloat = 10
        var alpha: CGFloat = 0.72
        var borderWidth: CGFloat = 0
        var ring: NSColor = .clear
        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
                DesignColor.popoverBackground.nsColor.withAlphaComponent(alpha).setFill()
                shape.fill()
                let width = borderWidth > 0 ? borderWidth : 0.5
                let inset = NSBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2),
                                         xRadius: radius - width / 2, yRadius: radius - width / 2)
                inset.lineWidth = width
                (borderWidth > 0 ? DesignColor.controlBorder.nsColor : ring).setStroke()
                inset.stroke()
            }
        }
    }

    /// annotate.html:255: the ✓ path `m5 12 4.5 4.5L19 7` on a 24 grid, stroke 2, round caps and joins, in --color-text.
    final class CheckView: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let s = bounds.width / 24
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 5 * s, y: 12 * s))
                path.line(to: NSPoint(x: 9.5 * s, y: 16.5 * s))
                path.line(to: NSPoint(x: 19 * s, y: 7 * s))
                path.lineWidth = 2 * s
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                DesignColor.textPrimary.nsColor.setStroke()
                path.stroke()
            }
        }
    }
}
