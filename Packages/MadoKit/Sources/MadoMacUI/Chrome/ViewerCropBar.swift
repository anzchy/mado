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
        case 36, 76: onReturn?()
        case 49: performClick(nil)
        default: super.keyDown(with: event)
        }
    }
}

/// Variant A: a single measured bar in place of the viewer's bottom tool groups.
public final class ViewerCropBar: NSView {
    public static let bottomInset: CGFloat = 14
    public static let gap: CGFloat = 6
    public static let horizontalPadding: CGFloat = 8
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

    public override func layout() {
        super.layout()
        let fixedWidth = Self.horizontalPadding * 2 + Self.gap * 3 + 1
        let normalLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let normalButtonFont = NSFont.systemFont(ofSize: 13)
        let normalLabel = max(96, ceil((sizeLabel.stringValue as NSString).size(
            withAttributes: [.font: normalLabelFont]).width) + 12)
        func normalButtonWidth(_ button: NSButton) -> CGFloat {
            max(52, ceil((button.title as NSString).size(withAttributes: [.font: normalButtonFont]).width) + 24)
        }
        let naturalContent = normalLabel + normalButtonWidth(cancelButton) + normalButtonWidth(acceptButton)
        var scale = min(1, max(0.1, (bounds.width - fixedWidth - 6) / naturalContent))
        func applyFonts() {
            guard abs(sizeLabel.font!.pointSize - 12 * scale) > 0.01 else { return }
            sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .regular)
            cancelButton.font = .systemFont(ofSize: 13 * scale)
            acceptButton.font = .systemFont(ofSize: 13 * scale)
            updateColors()
        }
        func widths() -> (CGFloat, CGFloat, CGFloat) {
            let label = max(96 * scale, ceil(sizeLabel.intrinsicContentSize.width) + 12 * scale)
            func button(_ value: NSButton) -> CGFloat {
                max(52 * scale, ceil((value.title as NSString).size(withAttributes: [.font: value.font!]).width)
                    + 24 * scale)
            }
            return (label, button(cancelButton), button(acceptButton))
        }
        for _ in 0..<4 {
            applyFonts()
            let (label, cancel, accept) = widths()
            let measured = label + cancel + accept
            if measured + fixedWidth <= bounds.width { break }
            scale *= max(0.1, (bounds.width - fixedWidth - 2) / measured)
        }
        applyFonts()
        let (labelWidth, cancelWidth, acceptWidth) = widths()
        let contentWidth = labelWidth + 1 + cancelWidth + acceptWidth + Self.gap * 3
        let barWidth = contentWidth + Self.horizontalPadding * 2
        let barHeight = Self.buttonHeight + Self.verticalPadding * 2
        let x = (bounds.width - barWidth) / 2
        let y = Self.bottomInset
        material.frame = NSRect(x: x, y: y, width: barWidth, height: barHeight)
        var next = x + Self.horizontalPadding
        sizeLabel.frame = NSRect(x: next, y: y + Self.verticalPadding + 5, width: labelWidth, height: 18)
        next += labelWidth + Self.gap
        separator.frame = NSRect(x: next, y: y + 11, width: 1, height: 18)
        next += 1 + Self.gap
        cancelButton.frame = NSRect(x: next, y: y + Self.verticalPadding, width: cancelWidth, height: Self.buttonHeight)
        next += cancelWidth + Self.gap
        acceptButton.frame = NSRect(x: next, y: y + Self.verticalPadding, width: acceptWidth, height: Self.buttonHeight)
        setAccessibilityChildren([sizeLabel, cancelButton, acceptButton])
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, material.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
