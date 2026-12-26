import AppKit

/// #1222 (P7-11, EDIT-08; spec #1218): the 存储 kind of the Result HUD (annotate.html:166-184, `?hud=saved`). ✓ 44×44,
/// 「已存储为」 14 pt medium, the written name 12 pt regular on one line, 在访达中显示 (`.btn`, 4 pt extra above), gap
/// 8, padding 20 24 16; its width fits the content between 148 and 360 and the space the window leaves. Only the name is
/// shortened, in the middle (the design's `feedback()` rule). Unlike 已拷贝 it takes pointer events over its whole frame
/// (OQ-3) and its button is a Tab stop; a real pointer move onto it or the button's focus holds it (`isHeld`).
extension AnnotateResultHUD {
    /// `.result-hud` padding 20px 24px 16px; `.hud-finder` margin-top 4px; `.btn` height 24px, padding 0 12px.
    static let savedTop: CGFloat = 20, savedSide: CGFloat = 24, savedBottom: CGFloat = 16
    static let finderExtraTop: CGFloat = 4, buttonHeight: CGFloat = 24, buttonPadding: CGFloat = 12
    /// `.btn` border: 1px; its width is auto, so the border adds to the text and padding (r1b Q3).
    static let buttonBorder: CGFloat = 1

    /// A frame of `content`'s size in a top-left container of `size`: centred in the image area with 16 pt margins; in
    /// Annotate Mode the area leaves out the strip's 64 pt and the HUD never goes into it; on the viewer there is no strip.
    public static func frame(in size: CGSize, content: CGSize, placement: Placement) -> CGRect {
        let right = placement == .annotate ? trailing : margin
        let areaWidth = size.width - margin - right, areaHeight = size.height - 2 * margin
        let limit = size.width - (placement == .annotate ? stripReserve : 0) - content.width
        let x = max(0, min(margin + (areaWidth - content.width) / 2, limit))
        let y = max(0, margin + (areaHeight - content.height) / 2)
        return CGRect(x: x, y: y, width: content.width, height: content.height)
    }

    /// annotate.html `feedback()`: the most characters that fit `width`, kept as a start, “…” and an end at least as long
    /// as the start (`tail = max(ceil(n/2), min(n-2, 16))`); a name that fits is returned whole.
    public static func middleTruncated(_ name: String, font: NSFont, width: CGFloat) -> String {
        guard measure(name, font) > width else { return name }
        let chars = Array(name)
        func shortened(_ n: Int) -> String {
            let tail = max(Int((Double(n) / 2).rounded(.up)), min(n - 2, 16)), head = n - tail
            return String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
        }
        var low = 2, high = chars.count - 1
        guard high > low else { return name }
        while low < high {
            let mid = (low + high + 1) / 2
            if measure(shortened(mid), font) <= width { low = mid } else { high = mid - 1 }
        }
        return shortened(low)
    }

    static func measure(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The whole sentence VoiceOver reads (aria-label 「已存储为 <name>」).
    var savedSentence: String { String(format: String(localized: "Saved as %@"), fileName ?? "") }

    static func makeNameField(_ name: String) -> NSTextField {
        let field = NSTextField(frame: .zero)
        let cell = AnnotateHUDNameCell(textCell: name)
        cell.isEditable = false
        cell.isSelectable = false
        cell.isBordered = false
        cell.drawsBackground = false
        cell.usesSingleLineMode = true
        cell.lineBreakMode = .byClipping
        field.cell = cell
        field.font = nameFont
        field.textColor = DesignColor.textPrimary.nsColor
        field.maximumNumberOfLines = 1
        field.refusesFirstResponder = true
        field.toolTip = name
        field.identifier = NSUserInterfaceItemIdentifier("annotate.hud.name")
        return field
    }

    /// Lays the parts out for a container of `container` (top-left, the HUD is flipped) and returns the HUD's size.
    func layoutSaved(container: CGSize) -> CGSize {
        guard let name, let button else { return bounds.size }
        let titleSize = label.intrinsicContentSize
        let titleWidth = ceil(titleSize.width), titleHeight = ceil(titleSize.height)
        let buttonWidth = Self.measure(button.title, Self.buttonFont) + 2 * Self.buttonPadding + 2 * Self.buttonBorder
        let lower = max(Self.side, max(Self.checkSide, titleWidth, buttonWidth) + 2 * Self.savedSide)
        let available = container.width - Self.margin - (placement == .annotate ? Self.trailing : Self.margin)
        let upper = max(lower, min(Self.maxWidth, available))
        let font = Self.nameFont
        let full = fileName ?? ""
        let width = min(upper, max(lower, Self.measure(full, font) + 2 * Self.savedSide))
        let room = width - 2 * Self.savedSide
        let shown = Self.middleTruncated(full, font: font, width: room)
        if name.stringValue != shown { name.stringValue = shown }
        let nameWidth = min(room, Self.measure(shown, font)), nameHeight = ceil(name.intrinsicContentSize.height)
        var y = Self.savedTop
        check.frame = NSRect(x: (width - Self.checkSide) / 2, y: y, width: Self.checkSide, height: Self.checkSide)
        y += Self.checkSide + Self.gap
        label.frame = NSRect(x: (width - titleWidth) / 2, y: y, width: titleWidth, height: titleHeight)
        y += titleHeight + Self.gap
        name.frame = NSRect(x: (width - nameWidth) / 2, y: y, width: nameWidth, height: nameHeight)
        y += nameHeight + Self.gap + Self.finderExtraTop
        button.frame = NSRect(x: (width - buttonWidth) / 2, y: y, width: buttonWidth, height: Self.buttonHeight)
        y += Self.buttonHeight + Self.savedBottom
        return CGSize(width: width, height: y)
    }

    static var buttonFont: NSFont { NSFont.systemFont(ofSize: 12) }
    /// `--font-size-ui-sm` 400.
    static var nameFont: NSFont { NSFont.systemFont(ofSize: 12) }

    @objc func revealClicked() { onReveal?() }

    /// Hold: a real pointer move inside it or its button's focus; reported on change.
    func refreshHold() {
        let held = pointerInside || buttonFocused
        guard held != isHeld else { return }
        isHeld = held
        onHoldChange?(held)
    }

    func refreshFocus() {
        buttonFocused = button != nil && window?.firstResponder === button
    }
}

/// The name's cell draws the text in its whole bounds, so a field as wide as the measured text shows all of it.
/// fix2: the string is drawn straight at the frame's origin. The stock drawing lays it out in a text container with
/// 2 pt line padding on each side, which shifted it 2 pt right of centre and cut its last 2 pt (device smoke 1225a).
final class AnnotateHUDNameCell: NSTextFieldCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect { rect }
    override func drawingRect(forBounds rect: NSRect) -> NSRect { rect }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let text = attributedStringValue
        let y = controlView.isFlipped ? cellFrame.minY : cellFrame.maxY - text.size().height
        text.draw(at: NSPoint(x: cellFrame.minX, y: y))
    }
}

/// 在访达中显示: page 39's `.btn` (24 high, padding 0 12, 1 px --color-border inside the width, radius 6, --color-bg,
/// ui-sm 400), the border --color-control-border under Increase Contrast. The strip's AnnotateButton refuses the focus
/// unless Full Keyboard Access is on; this one is always the HUD's Tab stop.
@MainActor final class AnnotateHUDButton: NSButton {
    var increaseContrast = false { didSet { if increaseContrast != oldValue { needsDisplay = true } } }

    init(title: String) {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        imagePosition = .noImage
        refusesFirstResponder = false
        focusRingType = .default
        identifier = NSUserInterfaceItemIdentifier("annotate.hud.finder")
        self.title = title
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isEnabled }
    /// The group's one control for VoiceOver (a borderless button cell would otherwise hide it).
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var title: String { didSet { refreshTitle() } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTitle()
    }

    private func refreshTitle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [.font: AnnotateResultHUD.buttonFont,
            .foregroundColor: DesignColor.textPrimary.nsColor, .paragraphStyle: paragraph])
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
            DesignColor.canvasBackground.nsColor.setFill()
            shape.fill()
            if isHighlighted {
                DesignColor.hoverBackground.nsColor.setFill()
                shape.fill()
            }
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
            edge.lineWidth = 1
            (increaseContrast ? DesignColor.controlBorder : DesignColor.divider).nsColor.setStroke()
            edge.stroke()
        }
        super.draw(dirtyRect)
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}
