import AppKit

@objc(MadoCropBarButton) private final class CropBarButton: NSButton {
    var onEscape: (() -> Void)?
    var onReturn: (() -> Void)?
    var onTab: ((Bool) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onEscape?()
        case 48: onTab?(event.modifierFlags.contains(.shift))
        // Return and Enter act only without ⌘, ⌃ or ⌥ (#1050 audit r3 L3).
        case 36, 76: if event.modifierFlags.intersection([.command, .control, .option]).isEmpty { onReturn?() }
        case 49: performClick(nil)
        default: super.keyDown(with: event)
        }
    }
}

/// Variant A: a single measured bar in place of the viewer's bottom tool groups.
public final class ViewerCropBar: NSView {
    public static let bottomInset: CGFloat = 14
    public static let gap: CGFloat = 6
    public static let horizontalPadding: CGFloat = 8 // variant A `.bar` padding 6px 8px
    public static let verticalPadding: CGFloat = 6
    public static let buttonHeight: CGFloat = 28

    public var onCancel: (() -> Void)?
    public var onAccept: (() -> Void)?
    public var onTab: ((Bool) -> Void)?
    private let material = NSVisualEffectView()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let separator = NSView()
    private let cancelButton = CropBarButton()
    private let acceptButton = CropBarButton()

    public var cancelKeyView: NSView { cancelButton }
    public var acceptKeyView: NSView { acceptButton }
    public var pixelSize: CGSize? {
        didSet {
            guard pixelSize != oldValue else { return }
            sizeLabel.stringValue = pixelSize.map { "\(Int($0.width)) × \(Int($0.height))" } ?? ""
            sizeLabel.setAccessibilityValue(sizeLabel.stringValue)
            // The bar speaks the size also when a narrow viewer leaves the label out.
            setAccessibilityValue(pixelSize == nil ? nil : sizeLabel.stringValue)
            needsLayout = true
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureBar()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureBar()
    }

    private func configureBar() {
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = false
        material.material = .popover
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 10
        material.layer?.masksToBounds = true
        addSubview(material)
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        sizeLabel.alignment = .center
        sizeLabel.setAccessibilityIdentifier("viewer.crop.size")
        addSubview(sizeLabel)
        separator.wantsLayer = true
        addSubview(separator)
        configure(cancelButton, title: String(localized: "Cancel"), identifier: "viewer.crop.cancel")
        configure(acceptButton, title: String(localized: "Accept"), identifier: "viewer.crop.accept")
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        acceptButton.target = self
        acceptButton.action = #selector(accept(_:))
        for button in [cancelButton, acceptButton] {
            button.onEscape = { [weak self] in self?.onCancel?() }
            button.onTab = { [weak self] reverse in self?.onTab?(reverse) }
        }
        cancelButton.onReturn = { [weak self] in self?.onCancel?() }
        acceptButton.onReturn = { [weak self] in self?.onAccept?() }
        addSubview(cancelButton)
        addSubview(acceptButton)
        updateColors()
    }

    public convenience init(frame: NSRect, localize: (String) -> String) {
        self.init(frame: frame)
        cancelButton.title = localize("Cancel")
        acceptButton.title = localize("Accept")
        updateColors()
        needsLayout = true
    }

    private func configure(_ button: NSButton, title: String, identifier: String) {
        button.title = title
        button.isBordered = false
        button.font = .systemFont(ofSize: 13)
        button.focusRingType = .exterior
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.setAccessibilityIdentifier(identifier)
    }

    @objc private func cancel(_ sender: NSButton) { onCancel?() }
    @objc private func accept(_ sender: NSButton) { onAccept?() }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            material.layer?.backgroundColor = DesignColor.popoverBackground.nsColor.withAlphaComponent(0.82).cgColor
            sizeLabel.textColor = DesignColor.textSecondary.nsColor
            separator.layer?.backgroundColor = DesignColor.divider.nsColor.cgColor
            cancelButton.layer?.backgroundColor = DesignColor.textPrimary.nsColor.withAlphaComponent(0.08).cgColor
            cancelButton.attributedTitle = NSAttributedString(string: cancelButton.title,
                attributes: [.foregroundColor: DesignColor.textPrimary.nsColor, .font: cancelButton.font!])
            acceptButton.layer?.backgroundColor = DesignColor.primaryFill.nsColor.cgColor
            acceptButton.attributedTitle = NSAttributedString(string: acceptButton.title,
                attributes: [.foregroundColor: DesignColor.onPrimary.nsColor, .font: acceptButton.font!])
        }
    }

    /// Variant A's spacing, then the tighter spacing a narrow viewer gets before anything is left out.
    private struct Spacing: Sendable {
        let barPadding: CGFloat, buttonPadding: CGFloat, sizePadding: CGFloat, sizeMinimum: CGFloat
        static let design = Spacing(barPadding: 8, buttonPadding: 12, sizePadding: 6, sizeMinimum: 96)
        static let tight = Spacing(barPadding: 4, buttonPadding: 8, sizePadding: 2, sizeMinimum: 0)
    }

    /// The design's font sizes always. When the bar and its side margins do not fit, the padding tightens first,
    /// then the size and the separator are left out (the bar still speaks the size); Cancel and Accept stay whole.
    public override func layout() {
        super.layout()
        func textWidth(_ text: String, _ font: NSFont?) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font!]).width)
        }
        let available = bounds.width - 2 * Self.bottomInset
        func widths(_ spacing: Spacing, withSize: Bool) -> (size: CGFloat, cancel: CGFloat, accept: CGFloat, bar: CGFloat) {
            let size = withSize ? max(spacing.sizeMinimum, textWidth(sizeLabel.stringValue, sizeLabel.font)
                + 2 * spacing.sizePadding) : 0
            let cancel = textWidth(cancelButton.title, cancelButton.font) + 2 * spacing.buttonPadding
            let accept = textWidth(acceptButton.title, acceptButton.font) + 2 * spacing.buttonPadding
            let content = (withSize ? size + Self.gap + 1 + Self.gap : 0) + cancel + Self.gap + accept
            return (size, cancel, accept, content + 2 * spacing.barPadding)
        }
        let hasSize = !sizeLabel.stringValue.isEmpty
        let layouts = hasSize ? [(Spacing.design, true), (Spacing.tight, true), (Spacing.tight, false)]
            : [(Spacing.design, false), (Spacing.tight, false)]
        var (spacing, showsSize) = layouts[layouts.count - 1]
        for layout in layouts.dropLast() where widths(layout.0, withSize: layout.1).bar <= available {
            (spacing, showsSize) = layout
            break
        }
        let measured = widths(spacing, withSize: showsSize)
        let barHeight = Self.buttonHeight + Self.verticalPadding * 2
        let x = ((bounds.width - measured.bar) / 2).rounded(.down)
        let y = Self.bottomInset
        material.frame = NSRect(x: x, y: y, width: measured.bar, height: barHeight)
        sizeLabel.isHidden = !showsSize
        separator.isHidden = !showsSize
        var next = x + spacing.barPadding
        if showsSize {
            sizeLabel.frame = NSRect(x: next, y: y + Self.verticalPadding + 5, width: measured.size, height: 18)
            next += measured.size + Self.gap
            separator.frame = NSRect(x: next, y: y + 11, width: 1, height: 18)
            next += 1 + Self.gap
        }
        cancelButton.frame = NSRect(x: next, y: y + Self.verticalPadding, width: measured.cancel, height: Self.buttonHeight)
        next += measured.cancel + Self.gap
        acceptButton.frame = NSRect(x: next, y: y + Self.verticalPadding, width: measured.accept, height: Self.buttonHeight)
        setAccessibilityChildren(showsSize ? [sizeLabel, cancelButton, acceptButton] : [cancelButton, acceptButton])
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, material.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
