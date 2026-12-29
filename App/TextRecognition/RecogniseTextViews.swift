import AppKit
import MadoApplication
import MadoMacUI

enum RecogniseTextNoticeKind { case success, warning }

@MainActor final class CaptureWorkingCancelButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { performClick(nil); return true }
}

/// Capture's nonactivating progress surface; its button works on the first mouse click.
@MainActor final class CaptureWorkingNoticeView: NSView {
    let label = NSTextField(labelWithString: "")
    let cancelButton = CaptureWorkingCancelButton(title: "", target: nil, action: nil)
    var onCancel: (() -> Void)?

    init(message: String, cancel: String, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("capture-text.working")
        label.stringValue = message
        label.font = .systemFont(ofSize: 12)
        label.textColor = DesignColor.textPrimary.nsColor
        cancelButton.title = cancel
        cancelButton.font = .systemFont(ofSize: 12)
        cancelButton.isBordered = false
        cancelButton.wantsLayer = true
        cancelButton.layer?.cornerRadius = 6
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.setAccessibilityLabel(cancel)
        floatSurface(self, radius: 17)
        addSubview(label)
        addSubview(cancelButton)
        frame.size = intrinsicContentSize
        layoutSubtreeIfNeeded()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func cancelPressed() { onCancel?() }
    override func accessibilityChildren() -> [Any]? { [label, cancelButton] }
    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: 12)
        let labelWidth = ceil((label.stringValue as NSString).size(withAttributes: [.font: font]).width) + 4
        let buttonWidth = ceil((cancelButton.title as NSString).size(withAttributes: [.font: font]).width) + 18
        return NSSize(width: 14 + labelWidth + 8 + buttonWidth + 14, height: 34)
    }
    override func layout() {
        super.layout()
        let buttonWidth = ceil((cancelButton.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width) + 18
        label.frame = NSRect(x: 14, y: 9, width: bounds.width - 14 - 8 - buttonWidth - 14, height: 16)
        cancelButton.frame = NSRect(x: bounds.width - 14 - buttonWidth, y: 5, width: buttonWidth, height: 24)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFloatSurface(self)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            label.textColor = DesignColor.textPrimary.nsColor
            cancelButton.contentTintColor = DesignColor.textPrimary.nsColor
            cancelButton.layer?.backgroundColor = DesignColor.hoverBackground.nsColor.cgColor
        }
    }
}

enum RecogniseTextEngineLabel {
    static func reason(_ reason: CloudFallbackReason?) -> String? {
        guard let reason else { return nil }
        return switch reason {
        case .quota: String(localized: "Baidu quota used up")
        case .auth: String(localized: "Baidu keys not valid")
        case .offline: String(localized: "No network")
        case .timeout: String(localized: "Baidu timed out")
        case .failure: String(localized: "Baidu failed")
        }
    }
    static func text(engine: TextRecognitionEngine, reason: CloudFallbackReason?) -> String {
        let name = engineName(engine)
        guard engine == .onDevice, let detail = self.reason(reason) else { return name }
        return name + " · " + detail
    }
    static func engineName(_ engine: TextRecognitionEngine) -> String {
        switch engine {
        case .onDevice: String(localized: "On-device Recognition")
        case .cloud: String(localized: "Baidu Cloud Recognition")
        }
    }
}

/// The 86% panel tint and shadow are native layers over a platform blur.
@MainActor private func floatSurface(_ view: NSView, radius: CGFloat) {
    view.wantsLayer = true
    view.layer?.cornerRadius = radius
    view.layer?.borderWidth = 0.5
    view.layer?.shadowRadius = 12
    view.layer?.shadowOffset = NSSize(width: 0, height: -8)
    let blur = NSVisualEffectView(frame: view.bounds)
    blur.material = .popover
    blur.blendingMode = .withinWindow
    blur.state = .active
    blur.wantsLayer = true
    blur.layer?.cornerRadius = radius
    blur.layer?.masksToBounds = true
    blur.autoresizingMask = [.width, .height]
    view.addSubview(blur, positioned: .below, relativeTo: nil)
    let tint = NSView(frame: view.bounds)
    tint.identifier = NSUserInterfaceItemIdentifier("recognise-text.panel-tint")
    tint.wantsLayer = true
    tint.layer?.cornerRadius = radius
    tint.layer?.masksToBounds = true
    tint.autoresizingMask = [.width, .height]
    view.addSubview(tint, positioned: .above, relativeTo: blur)
    refreshFloatSurface(view)
}

@MainActor private func refreshFloatSurface(_ view: NSView) {
    guard let tint = view.subviews.first(where: { $0.identifier?.rawValue == "recognise-text.panel-tint" }) else { return }
    let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        tint.layer?.backgroundColor = DesignColor.popoverBackground.nsColor.withAlphaComponent(0.86).cgColor
        view.layer?.borderColor = DesignColor.divider.nsColor.cgColor
        view.layer?.shadowColor = (isDark ? NSColor.black : DesignColor.textPrimary.nsColor).cgColor
    }
    view.layer?.shadowOpacity = isDark ? 0.45 : 0.08
}

@MainActor final class RecogniseTextEditor: NSTextView {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) {
        // #687 fix r5 (F5): an Esc no input method took while composing drops the composition, as Pinyin's Esc does;
        // it never closes the panel or commits the half-typed text.
        if hasMarkedText() {
            insertText("", replacementRange: markedRange())
            unmarkText()
            return
        }
        onEscape?()
    }
    // #687 fix r5 (F5/F6): the panel's key routing moves focus on Tab; a Tab that reaches the editor (while composing)
    // is not typed into the recognised text.
    override func insertTab(_ sender: Any?) {}
    override func insertBacktab(_ sender: Any?) {}
    // #687 fix r5 (F7): Edit › 撤销/重做 act on the editor's own stack, which ends with the panel.
    @objc func undo(_ sender: Any?) { undoManager?.undo() }
    @objc func redo(_ sender: Any?) { undoManager?.redo() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == NSSelectorFromString("undo:") { return undoManager?.canUndo == true }
        if item.action == NSSelectorFromString("redo:") { return undoManager?.canRedo == true }
        return super.validateUserInterfaceItem(item)
    }
}

/// #687 fix r5 (F6): 拷贝 and 关闭 take keyboard focus like Mado's other controls.
@MainActor final class RecogniseTextKeyButton: NSButton {
    override var acceptsFirstResponder: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
}

@MainActor final class RecogniseTextNoticeView: NSView {
    let iconView = NSImageView(frame: .zero)
    let messageLabel = NSTextField(labelWithString: "")
    let engineTag = NSTextField(labelWithString: "")
    let reasonLabel = NSTextField(labelWithString: "")
    private var reasonWidth: CGFloat {
        ceil((reasonLabel.stringValue as NSString).size(withAttributes: [.font: reasonLabel.font ?? NSFont.systemFont(ofSize: 12)]).width) + 4
    }
    let kind: RecogniseTextNoticeKind
    var onOpen: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    /// #687 fix r5b (F9): keyboard focus (`false` argument: accessibility) arrived or left.
    var onFocusChange: ((_ keyboard: Bool, _ focused: Bool) -> Void)?
    var compactWidth: CGFloat? { didSet { if oldValue != compactWidth { needsLayout = true } } }
    private var tracking: NSTrackingArea?
    /// #687 fix r5b (F12): the notice appeared under the pointer, so its tracking area starts inside and the
    /// pointer leaving sends an exit.
    var startsUnderPointer = false { didSet { if oldValue != startsUnderPointer { updateTrackingAreas() } } }
    override var acceptsFirstResponder: Bool { kind == .success }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
    /// #687c: the Capture helper's notice sits in a panel that is never key, so its first click must open the panel.
    /// The viewer keeps AppKit's default.
    var acceptsFirstClick = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { acceptsFirstClick }
    override func isAccessibilityElement() -> Bool { !isHiddenOrHasHiddenAncestor }
    override func accessibilityChildren() -> [Any]? { [] }
    override func setAccessibilityFocused(_ focused: Bool) {
        onFocusChange?(false, focused)
        if focused && kind == .success { _ = window?.makeFirstResponder(self) }
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true, true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(true, false) }
        return resigned
    }
    override func responds(to aSelector: Selector!) -> Bool {
        if kind != .success && aSelector == NSSelectorFromString("accessibilityPerformPress") { return false }
        return super.responds(to: aSelector)
    }

    init(message: String, engine: String?, reason: String? = nil, kind: RecogniseTextNoticeKind, onOpen: (() -> Void)?) {
        self.kind = kind
        self.onOpen = onOpen
        super.init(frame: .zero)
        messageLabel.stringValue = message
        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = DesignColor.textPrimary.nsColor
        messageLabel.lineBreakMode = .byClipping
        messageLabel.maximumNumberOfLines = 1
        iconView.image = NSImage(systemSymbolName: kind == .success ? "checkmark" : "exclamationmark.triangle",
                                accessibilityDescription: nil)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = kind == .success
            ? NSColor(srgbRed: 22.0/255, green: 163.0/255, blue: 74.0/255, alpha: 1)
            : DesignColor.textSecondary.nsColor
        engineTag.stringValue = engine ?? ""
        engineTag.font = .systemFont(ofSize: 12)
        engineTag.textColor = DesignColor.textPrimary.nsColor
        engineTag.alignment = .center
        engineTag.wantsLayer = true
        engineTag.layer?.cornerRadius = 9
        engineTag.layer?.backgroundColor = DesignColor.hoverBackground.nsColor.cgColor
        engineTag.isHidden = engine == nil
        reasonLabel.stringValue = reason.map { "· " + $0 } ?? ""
        reasonLabel.font = .systemFont(ofSize: 12)
        reasonLabel.textColor = DesignColor.textPrimary.nsColor
        reasonLabel.isHidden = reason == nil
        floatSurface(self, radius: 17)
        addSubview(iconView); addSubview(messageLabel); addSubview(engineTag); addSubview(reasonLabel)
        refreshInnerAppearance()
        setAccessibilityIdentifier("recognise-text.notice")
        setAccessibilityRole(kind == .success ? .button : .staticText)
        setAccessibilityLabel(message + (engine.map { " · " + $0 } ?? "") + (reason.map { " · " + $0 } ?? ""))
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFloatSurface(self)
        refreshInnerAppearance()
    }
    private func refreshInnerAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            engineTag.layer?.backgroundColor = DesignColor.hoverBackground.nsColor.cgColor
            iconView.contentTintColor = kind == .success
                ? NSColor(srgbRed: 22.0/255, green: 163.0/255, blue: 74.0/255, alpha: 1)
                : DesignColor.textSecondary.nsColor
            messageLabel.textColor = DesignColor.textPrimary.nsColor
            engineTag.textColor = DesignColor.textPrimary.nsColor
            reasonLabel.textColor = DesignColor.textPrimary.nsColor
        }
    }
    override var intrinsicContentSize: NSSize {
        if let compactWidth { return NSSize(width: compactWidth, height: reasonLabel.isHidden ? 56 : 78) }
        let labelWidth = ceil((messageLabel.stringValue as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width)
        let tagWidth = engineTag.isHidden ? 0 : ceil(engineTag.intrinsicContentSize.width) + 12
        let extraReasonWidth = reasonLabel.isHidden ? 0 : 8 + reasonWidth
        return NSSize(width: 14 + 16 + 8 + labelWidth + (engineTag.isHidden ? 0 : 8 + tagWidth) + extraReasonWidth + 14, height: 34)
    }
    override func layout() {
        super.layout()
        if compactWidth != nil {
            let available = max(0, bounds.width - 52)
            messageLabel.font = .systemFont(ofSize: 11)
            messageLabel.lineBreakMode = engineTag.isHidden ? .byWordWrapping : .byClipping
            messageLabel.maximumNumberOfLines = engineTag.isHidden ? 2 : 1
            let extra: CGFloat = reasonLabel.isHidden ? 0 : 22
            iconView.frame = NSRect(x: 14, y: (engineTag.isHidden ? 20 : 31) + extra, width: 16, height: 16)
            messageLabel.frame = NSRect(x: 38, y: (engineTag.isHidden ? 12 : 30) + extra,
                                         width: available, height: engineTag.isHidden ? 32 : 16)
            if !engineTag.isHidden {
                engineTag.frame = NSRect(x: 38, y: 8 + extra,
                                         width: ceil(engineTag.intrinsicContentSize.width) + 12, height: 18)
            }
            if !reasonLabel.isHidden {
                reasonLabel.frame = NSRect(x: 38, y: 8, width: available, height: 16)
            }
            return
        }
        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.lineBreakMode = .byClipping
        messageLabel.maximumNumberOfLines = 1
        iconView.frame = NSRect(x: 14, y: 9, width: 16, height: 16)
        messageLabel.frame = NSRect(x: 38, y: 9, width: ceil(messageLabel.intrinsicContentSize.width), height: 16)
        if !engineTag.isHidden {
            engineTag.frame = NSRect(x: messageLabel.frame.maxX + 8, y: 8,
                                     width: ceil(engineTag.intrinsicContentSize.width) + 12, height: 18)
        }
        if !reasonLabel.isHidden {
            reasonLabel.frame = NSRect(x: engineTag.frame.maxX + 8, y: 9,
                                       width: reasonWidth, height: 16)
        }
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if startsUnderPointer { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // Use AppKit's coordinate conversion, then make the entire capsule one target.
        super.hitTest(point) == nil ? nil : self
    }
    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
    private func activate() { if kind == .success { onOpen?() } }
    override func mouseDown(with event: NSEvent) { activate() }
    override func accessibilityPerformPress() -> Bool {
        guard kind == .success else { return false }
        // #687 fix r5: opening replaces this element with the panel. Removing the AX target inside its own action
        // likely made AXPress report kAXErrorFailure, so the press answers first and opens on the next turn.
        Task { @MainActor [weak self] in self?.activate() }
        return true
    }
    override func keyDown(with event: NSEvent) {
        let character = event.charactersIgnoringModifiers
        if kind == .success,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           (character == " " || character == "\r") {
            activate()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor final class RecogniseTextPanelView: NSView, NSTextViewDelegate {
    private static let tagRowOffset: CGFloat = 26
    private static let tagRowHeight: CGFloat = 18
    private static let reasonRowGap: CGFloat = 4
    let titleLabel = NSTextField(labelWithString: String(localized: "Recognised Text"))
    let engineTag = NSTextField(labelWithString: "")
    let reasonLabel = NSTextField(labelWithString: "")
    private var reasonWidth: CGFloat {
        ceil(reasonLabel.intrinsicContentSize.width) + 4
    }
    let closeButton = RecogniseTextKeyButton(frame: .zero)
    let scrollView = NSScrollView(frame: .zero)
    let textView = RecogniseTextEditor(frame: .zero)
    let footerLabel = NSTextField(labelWithString: String(localized: "You can edit before copying again"))
    private var restingHint = String(localized: "You can edit before copying again")
    private var showingCopiedConfirmation = false
    var editorHeight: CGFloat = 150 { didSet { if oldValue != editorHeight { needsLayout = true } } }
    let copyButton = RecogniseTextKeyButton(frame: .zero)
    /// #879: 按表格重新识别 (states 38, 40), shown only when the panel's owner can run Recognise Table on the original.
    let recogniseTableButton = RecogniseTextKeyButton(frame: .zero)
    var onEdit: ((String) -> Void)?
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?
    var onRecogniseTable: (() -> Void)?

    init(text: String, engine: String, reason: String? = nil, onEdit: ((String) -> Void)?, onCopy: (() -> Void)?, onClose: (() -> Void)?,
         onRecogniseTable: (() -> Void)? = nil) {
        self.onEdit = onEdit; self.onCopy = onCopy; self.onClose = onClose; self.onRecogniseTable = onRecogniseTable
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 242))
        floatSurface(self, radius: 10)
        setAccessibilityIdentifier("recognise-text.panel")
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Recognised Text"))
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = DesignColor.textPrimary.nsColor
        engineTag.stringValue = engine
        engineTag.font = .systemFont(ofSize: 12)
        engineTag.alignment = .center
        engineTag.wantsLayer = true
        engineTag.layer?.cornerRadius = 9
        engineTag.layer?.backgroundColor = DesignColor.hoverBackground.nsColor.cgColor
        reasonLabel.stringValue = reason.map { "· " + $0 } ?? ""
        reasonLabel.font = .systemFont(ofSize: 12)
        reasonLabel.isHidden = reason == nil
        setAccessibilityLabel(String(localized: "Recognised Text") + " · " + engine + (reason.map { " · " + $0 } ?? ""))
        // The group speaks the header once; its visual fields do not add duplicate AX leaves.
        titleLabel.setAccessibilityElement(false)
        engineTag.setAccessibilityElement(false)
        reasonLabel.setAccessibilityElement(false)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close"))
        closeButton.imagePosition = .imageOnly
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 6
        closeButton.target = self; closeButton.action = #selector(closePressed)
        closeButton.setAccessibilityIdentifier("recognise-text.close")
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = DesignColor.inputBackground.nsColor
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 6
        scrollView.layer?.borderColor = DesignColor.divider.nsColor.cgColor
        scrollView.layer?.borderWidth = 1
        textView.isEditable = true
        textView.isSelectable = true
        // #687 fix r5 (F7): plain recognised text with typing undo, and nothing rewritten behind the user's back.
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = DesignColor.textPrimary.nsColor
        textView.backgroundColor = DesignColor.inputBackground.nsColor
        textView.string = text
        textView.delegate = self
        textView.onEscape = { [weak self] in self?.onClose?() }
        textView.setAccessibilityIdentifier("recognise-text.editor")
        scrollView.documentView = textView
        footerLabel.font = .systemFont(ofSize: 12)
        footerLabel.textColor = DesignColor.textSecondary.nsColor
        copyButton.title = String(localized: "Copy")
        copyButton.font = .systemFont(ofSize: 12)
        copyButton.isBordered = false
        copyButton.wantsLayer = true
        copyButton.layer?.cornerRadius = 6
        copyButton.layer?.backgroundColor = DesignColor.primaryFill.nsColor.cgColor
        copyButton.contentTintColor = DesignColor.onPrimary.nsColor
        copyButton.target = self; copyButton.action = #selector(copyPressed)
        copyButton.setAccessibilityIdentifier("recognise-text.copy")
        // State 38 .btn: 26 high, 12 pt padding, a 1 pt --color-border edge on --color-bg, before the primary 拷贝.
        recogniseTableButton.title = String(localized: "Recognise as Table")
        recogniseTableButton.font = .systemFont(ofSize: 12)
        recogniseTableButton.isBordered = false
        recogniseTableButton.wantsLayer = true
        recogniseTableButton.layer?.cornerRadius = 6
        recogniseTableButton.layer?.borderWidth = 1
        (recogniseTableButton.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        recogniseTableButton.toolTip = recogniseTableButton.title
        recogniseTableButton.target = self; recogniseTableButton.action = #selector(recogniseTablePressed)
        recogniseTableButton.setAccessibilityIdentifier("recognise-text.recognise-table")
        recogniseTableButton.isHidden = onRecogniseTable == nil
        for child in [titleLabel, engineTag, reasonLabel, closeButton, scrollView, footerLabel, recogniseTableButton, copyButton] {
            addSubview(child)
        }
        refreshInnerAppearance()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityChildren() -> [Any]? {
        [scrollView, copyButton, closeButton] + (recogniseTableButton.isHidden ? [] : [recogniseTableButton])
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFloatSurface(self)
        refreshInnerAppearance()
    }
    private func refreshInnerAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            engineTag.layer?.backgroundColor = DesignColor.hoverBackground.nsColor.cgColor
            scrollView.layer?.borderColor = DesignColor.divider.nsColor.cgColor
            scrollView.backgroundColor = DesignColor.inputBackground.nsColor
            textView.backgroundColor = DesignColor.inputBackground.nsColor
            copyButton.layer?.backgroundColor = DesignColor.primaryFill.nsColor.cgColor
            copyButton.contentTintColor = DesignColor.onPrimary.nsColor
            recogniseTableButton.layer?.borderColor = DesignColor.divider.nsColor.cgColor
            recogniseTableButton.layer?.backgroundColor = DesignColor.canvasBackground.nsColor.cgColor
            recogniseTableButton.contentTintColor = DesignColor.textPrimary.nsColor
            titleLabel.textColor = DesignColor.textPrimary.nsColor
            reasonLabel.textColor = DesignColor.textPrimary.nsColor
            textView.textColor = DesignColor.textPrimary.nsColor
            footerLabel.textColor = DesignColor.textSecondary.nsColor
        }
    }
    func usesStackedHeader(at width: CGFloat) -> Bool {
        guard !reasonLabel.isHidden else {
            let titleWidth = ceil(titleLabel.intrinsicContentSize.width) + 4
            let tagWidth = ceil(engineTag.intrinsicContentSize.width) + 12
            return 12 + titleWidth + 8 + tagWidth + 8 + 26 + 12 > width
        }
        let tagWidth = ceil(engineTag.intrinsicContentSize.width) + 12
        return 12 + tagWidth + 8 + reasonWidth > width - 12
    }
    private func hintSize(at width: CGFloat) -> NSSize {
        guard let cell = footerLabel.cell?.copy() as? NSTextFieldCell else { return .zero }
        cell.stringValue = hintText
        cell.usesSingleLineMode = false
        cell.lineBreakMode = .byWordWrapping
        let bounds = NSRect(x: 0, y: 0, width: max(1, width), height: 32)
        let drawing = cell.drawingRect(forBounds: bounds)
        let font = footerLabel.font ?? NSFont.systemFont(ofSize: 12)
        let text = (hintText as NSString).boundingRect(
            with: NSSize(width: max(1, drawing.width / 1.005), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
        return NSSize(width: ceil(text.width) + max(0, bounds.width - drawing.width),
                      height: ceil(text.height) + max(0, bounds.height - drawing.height))
    }
    private var hintText: String { showingCopiedConfirmation ? restingHint : footerLabel.stringValue }
    private func buttonStart(at width: CGFloat) -> CGFloat {
        let copyWidth = max(48, ceil(copyButton.intrinsicContentSize.width) + 24)
        let copyX = width - 12 - copyWidth
        guard !recogniseTableButton.isHidden else { return copyX }
        let tableWidth = min(ceil(recogniseTableButton.intrinsicContentSize.width) + 24,
                             max(0, copyX - 8 - 12))
        return copyX - 8 - tableWidth
    }
    func verticalLayout(at width: CGFloat) -> (stackedHeader: Bool, stackedFooter: Bool, headerExtra: CGFloat, height: CGFloat) {
        let stackedHeader = usesStackedHeader(at: width)
        let room = max(0, buttonStart(at: width) - 8 - 12)
        let stackedFooter = hintSize(at: room).height.rounded(.up) > 33
        let stackedHintHeight = max(32, hintSize(at: width - 24).height.rounded(.up))
        let headerExtra: CGFloat = reasonLabel.isHidden
            ? (stackedHeader ? Self.tagRowOffset : 0)
            : (stackedHeader ? Self.tagRowOffset + Self.tagRowHeight + Self.reasonRowGap : Self.tagRowOffset)
        return (stackedHeader, stackedFooter, headerExtra,
                242 + headerExtra + (stackedFooter ? stackedHintHeight : 0) + editorHeight - 150)
    }
    override func layout() {
        super.layout()
        let width = bounds.width
        let vertical = verticalLayout(at: width)
        let stackedFooter = vertical.stackedFooter
        let hasReason = !reasonLabel.isHidden
        let stackedHeader = vertical.stackedHeader
        let headY = bounds.height - 12 - 26
        titleLabel.frame = NSRect(x: 12, y: headY + 5, width: ceil(titleLabel.intrinsicContentSize.width) + 4, height: 16)
        engineTag.frame = NSRect(x: stackedHeader || hasReason ? 12 : titleLabel.frame.maxX + 8,
                                 y: stackedHeader || hasReason ? headY - Self.tagRowOffset : headY + 4,
                                 width: ceil(engineTag.intrinsicContentSize.width) + 12, height: Self.tagRowHeight)
        if hasReason {
            reasonLabel.frame = NSRect(x: stackedHeader ? 12 : engineTag.frame.maxX + 8,
                y: stackedHeader ? headY - vertical.headerExtra : headY - Self.tagRowOffset + 1,
                width: reasonWidth, height: 16)
        }
        closeButton.frame = NSRect(x: width - 38, y: headY, width: 26, height: 26)
        scrollView.frame = NSRect(x: 12, y: headY - 8 - vertical.headerExtra - editorHeight,
                                  width: width - 24, height: editorHeight)
        textView.frame.size.width = scrollView.contentSize.width
        textView.minSize = NSSize(width: scrollView.contentSize.width, height: editorHeight)
        textView.maxSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        let buttonWidth = max(48, ceil(copyButton.intrinsicContentSize.width) + 24)
        copyButton.frame = NSRect(x: width - 12 - buttonWidth, y: 12, width: buttonWidth, height: 26)
        // #879: 按表格重新识别 sits 8 pt before 拷贝 (state 38 .foot gap 8); at the narrowest width it takes the room
        // left of 拷贝 and may truncate (the full name stays in its tooltip).
        var buttonsMinX = copyButton.frame.minX
        if !recogniseTableButton.isHidden {
            let tableWidth = min(ceil(recogniseTableButton.intrinsicContentSize.width) + 24, max(0, buttonsMinX - 8 - 12))
            recogniseTableButton.frame = NSRect(x: buttonsMinX - 8 - tableWidth, y: 12, width: tableWidth, height: 26)
            buttonsMinX = recogniseTableButton.frame.minX
        }
        // The resting hint determines this row even while the short Copied confirmation is visible.
        let room = buttonsMinX - 8 - 12
        let restingWidth = ceil(hintSize(at: 10_000).width * 1.005)
        let twoLines = stackedFooter || restingWidth > room
        footerLabel.maximumNumberOfLines = stackedFooter ? 0 : (twoLines ? 2 : 1)
        footerLabel.usesSingleLineMode = !twoLines
        footerLabel.lineBreakMode = twoLines ? .byWordWrapping : .byClipping
        footerLabel.frame = stackedFooter
            ? NSRect(x: 12, y: 44, width: width - 24, height: max(32, hintSize(at: width - 24).height.rounded(.up)))
            : twoLines ? NSRect(x: 12, y: 9, width: max(0, room), height: 32)
            : NSRect(x: 12, y: 17, width: restingWidth, height: 16)
    }
    @objc private func closePressed() { onClose?() }
    @objc private func copyPressed() { onCopy?() }
    @objc private func recogniseTablePressed() { onRecogniseTable?() }
    func textDidChange(_ notification: Notification) { onEdit?(textView.string) }
    /// #687 fix r5 (F7): the editor's typing undo lives and ends with this panel.
    private let editorUndo = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { editorUndo }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { editorUndo.removeAllActions() }
    }
    func showCopiedConfirmation(_ copied: Bool) {
        if copied && !showingCopiedConfirmation { restingHint = footerLabel.stringValue }
        showingCopiedConfirmation = copied
        footerLabel.stringValue = copied ? String(localized: "Copied") : restingHint
        needsLayout = true
    }
}

/// #687 fix r5b (F8): where the floating surface may sit, in the overlay's coordinates. `trailingEdge` is the
/// right edge it keeps 20 pt from (nil: the overlay's own); `obstacles` are the viewer controls it must not cover.
struct RecogniseTextPlacement {
    var trailingEdge: CGFloat?
    var obstacles: [NSRect]
}

/// Transparent across the content except for the active floating surface.
@MainActor final class RecogniseTextOverlay: NSView {
    private(set) var noticeView: RecogniseTextNoticeView?
    private(set) var panelView: RecogniseTextPanelView?
    var onDismiss: (() -> Void)?
    var onNoticeChange: (() -> Void)?
    /// The viewer can expand its window before a newly taller panel is placed.
    var onPanelFramePlanned: ((NSRect) -> Void)?
    /// #687 fix r5: runs a removal that takes the first responder with it, so the owner can hand focus on.
    var handOffFocus: ((_ removal: () -> Void) -> Void)?
    private let scheduleDismiss: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var dismissalGeneration = UUID()
    /// #687 fix r5b (F9): what holds the notice: the pointer over it, keyboard focus, VoiceOver focus. While any
    /// holds, no dismissal runs; when the last lets go, the 5 s count starts again.
    private enum Hold { case hover, keyboard, accessibility }
    private var holds: Set<Hold> = []
    /// #687 fix r5b (F8): the viewer's controls to keep clear of; nil keeps the plain 20 pt corner.
    var placement: (() -> RecogniseTextPlacement)?
    /// #687 fix r5b (F12): where the pointer rests, in window coordinates; nil asks the window.
    var pointerLocation: (() -> NSPoint?)?
    private var pointerChecked = false
    /// The gap above an obstacle: the design system's 8 pt spacing step.
    static let obstacleGap = CGFloat(DesignMetrics.spacing[1])
    /// #687 fix r6: the narrowest panel (and compact notice) placed left of the Inspector column.
    static let columnFloor: CGFloat = 200

    init(frame: NSRect = .zero,
         scheduleDismiss: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { interval, action in
             Task { try? await Task.sleep(for: .seconds(interval)); action() }
         }) {
        self.scheduleDismiss = scheduleDismiss
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityChildren() -> [Any]? {
        if let working = subviews.first(where: { $0 is CaptureWorkingNoticeView }) { return [working] }
        if let noticeView { return [noticeView] }
        if let panelView { return [panelView] }
        return []
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let result = super.hitTest(point)
        return result === self ? nil : result
    }
    override func layout() {
        super.layout()
        let place = placement?()
        let trailing = place?.trailingEdge ?? bounds.maxX
        if let noticeView {
            noticeView.compactWidth = nil
            let available = max(0, trailing - bounds.minX - 40)
            if noticeView.intrinsicContentSize.width > available { noticeView.compactWidth = available }
            noticeView.frame = surfaceFrame(size: noticeView.intrinsicContentSize, trailing: trailing, place: place)
            checkRestingPointer(noticeView)
        }
        if let panelView {
            panelView.editorHeight = 150
            let desired = plannedPanelFrame(place: place)
            onPanelFramePlanned?(desired)
            var frame = plannedPanelFrame(place: placement?())
            let available = max(1, bounds.maxY - frame.minY - 20)
            if frame.height > available {
                panelView.editorHeight = max(1, 150 - (frame.height - available))
                frame = plannedPanelFrame(place: placement?())
            }
            if frame.maxY > bounds.maxY - 20 {
                frame.origin.y = max(bounds.minY, bounds.maxY - 20 - frame.height)
            }
            panelView.frame = frame
        }
    }
    /// The panel's frame in the current bounds: up to 380 wide, taller when narrow.
    func plannedPanelFrame() -> NSRect { plannedPanelFrame(place: placement?()) }
    private func plannedPanelFrame(place: RecogniseTextPlacement?) -> NSRect {
        let trailing = place?.trailingEdge ?? bounds.maxX
        let width = max(0, min(380, trailing - bounds.minX - 40))
        let height = panelView?.verticalLayout(at: width).height ?? 242
        return surfaceFrame(size: NSSize(width: width, height: height), trailing: trailing, place: place)
    }
    /// 20 pt from the trailing edge; the bottom edge 20 pt up, or `obstacleGap` above the highest control under it.
    private func surfaceFrame(size: NSSize, trailing: CGFloat, place: RecogniseTextPlacement?) -> NSRect {
        let minX = trailing - 20 - size.width
        let clearTop = (place?.obstacles ?? [])
            .filter { $0.maxX > minX && $0.minX < minX + size.width }
            .map { $0.maxY + Self.obstacleGap }
            .max() ?? 0
        return NSRect(x: minX, y: max(20, clearTop), width: size.width, height: size.height)
    }
    func showNotice(message: String, engine: String?, reason: String? = nil, kind: RecogniseTextNoticeKind, onOpen: (() -> Void)?) {
        clear()
        let view = RecogniseTextNoticeView(message: message, engine: engine, reason: reason, kind: kind, onOpen: onOpen)
        view.onHoverChange = { [weak self] inside in self?.setHold(.hover, inside) }
        view.onFocusChange = { [weak self] keyboard, focused in self?.setHold(keyboard ? .keyboard : .accessibility, focused) }
        addSubview(view)
        noticeView = view
        pointerChecked = false
        needsLayout = true
        onNoticeChange?()
        armDismissal()
    }
    func showPanel(text: String, engine: String, reason: String? = nil, onEdit: ((String) -> Void)?, onCopy: (() -> Void)?, onClose: (() -> Void)?,
                   onRecogniseTable: (() -> Void)? = nil) {
        // Notice → panel: the editor takes focus next, so there is no handoff to the canvas in between.
        clear(handingOffFocus: false)
        let view = RecogniseTextPanelView(text: text, engine: engine, reason: reason, onEdit: onEdit, onCopy: onCopy, onClose: onClose,
                                          onRecogniseTable: onRecogniseTable)
        addSubview(view)
        panelView = view
        needsLayout = true
        onNoticeChange?()
    }
    func clear() { clear(handingOffFocus: true) }
    private func clear(handingOffFocus: Bool) {
        dismissalGeneration = UUID()
        holds = []
        noticeView?.onHoverChange = nil
        noticeView?.onFocusChange = nil
        let removal = {
            self.noticeView?.removeFromSuperview(); self.noticeView = nil
            self.panelView?.removeFromSuperview(); self.panelView = nil
        }
        if handingOffFocus, holdsFirstResponder, let handOffFocus { handOffFocus(removal) } else { removal() }
        onNoticeChange?()
    }
    /// The first responder is the notice, the panel, or inside one of them (the editor).
    private var holdsFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return [noticeView as NSView?, panelView].contains { $0.map { responder === $0 || responder.isDescendant(of: $0) } ?? false }
    }
    /// Tracking areas report only crossings, so a notice that appears under a still pointer never hears it enter.
    /// The first layout asks where the pointer is.
    private func checkRestingPointer(_ notice: RecogniseTextNoticeView) {
        guard !pointerChecked, window != nil else { return }
        pointerChecked = true
        guard let point = pointerLocation?() ?? window?.mouseLocationOutsideOfEventStream,
              notice.convert(notice.bounds, to: nil).contains(point) else { return }
        notice.startsUnderPointer = true
        setHold(.hover, true)
    }
    private func setHold(_ hold: Hold, _ on: Bool) {
        guard noticeView != nil, holds.contains(hold) != on else { return }
        if on { holds.insert(hold) } else { holds.remove(hold) }
        dismissalGeneration = UUID()
        if holds.isEmpty { armDismissal() }
    }
    private func armDismissal() {
        let token = dismissalGeneration
        scheduleDismiss(5) { [weak self] in
            guard let self, self.dismissalGeneration == token, self.holds.isEmpty, self.noticeView != nil else { return }
            self.clear()
            self.onDismiss?()
        }
    }
}
