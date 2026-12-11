import AppKit
import MadoApplication
import Observation

/// Native choices for one export. The host opens NSSavePanel after the immutable submission.
@MainActor final class ExportOptionsSheet: NSViewController {
    typealias Localize = (String) -> String
    let model: ExportOptionsModel
    let formatPopup = NSPopUpButton()
    let sizePopup = NSPopUpButton()
    let qualitySlider = NSSlider()
    let metadataPopup = NSPopUpButton()
    let qualityRow = NSView()
    let estimateLabel = NSTextField(labelWithString: "")
    let cancelButton = NSButton()
    let exportButton = NSButton()
    private let localize: Localize
    private let onCancel: () -> Void
    private let onSubmit: (ExportSubmission) -> Void
    let titleLabel = NSTextField(labelWithString: "")
    let formatLabel = NSTextField(labelWithString: "")
    let sizeLabel = NSTextField(labelWithString: "")
    let qualityLabel = NSTextField(labelWithString: "")
    let metadataLabel = NSTextField(labelWithString: "")
    let qualityValue = NSTextField(labelWithString: "")
    private var sheetWindow: NSWindow?
    private weak var parentWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private var finished = false

    init(model: ExportOptionsModel, localize: @escaping Localize = {
        String(localized: String.LocalizationValue($0 == "Size" ? "Export Size" : $0))
    },
         onCancel: @escaping () -> Void, onSubmit: @escaping (ExportSubmission) -> Void) {
        self.model = model
        self.localize = localize
        self.onCancel = onCancel
        self.onSubmit = onSubmit
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: 334))
        view = root
        titleLabel.stringValue = localize("Export")
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        for (label, key) in [(formatLabel, "Format"), (sizeLabel, "Size"),
                             (qualityLabel, "JPEG Quality"), (metadataLabel, "Metadata")] {
            label.stringValue = localize(key)
            label.font = .systemFont(ofSize: 13)
        }
        formatPopup.addItems(withTitles: ["JPEG", "PNG"])
        metadataPopup.addItems(withTitles: [localize("Remove GPS, Keep Other Metadata"),
                                            localize("Keep All"), localize("Remove All")])
        for (popup, id, action) in [(formatPopup, "export.format", #selector(formatChanged(_:))),
                                    (sizePopup, "export.size", #selector(sizeChanged(_:))),
                                    (metadataPopup, "export.metadata", #selector(metadataChanged(_:)))] {
            popup.font = .systemFont(ofSize: 13)
            popup.setAccessibilityIdentifier(id)
            popup.target = self
            popup.action = action
        }
        formatPopup.setAccessibilityLabel(localize("Format"))
        sizePopup.setAccessibilityLabel(localize("Size"))
        metadataPopup.setAccessibilityLabel(localize("Metadata"))
        qualitySlider.minValue = 0
        qualitySlider.maxValue = 100
        qualitySlider.target = self
        qualitySlider.action = #selector(qualityChanged(_:))
        qualitySlider.setAccessibilityIdentifier("export.quality")
        qualitySlider.setAccessibilityLabel(localize("JPEG Quality"))
        qualityValue.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        qualityValue.alignment = .right
        estimateLabel.font = .systemFont(ofSize: 12)
        estimateLabel.textColor = .secondaryLabelColor
        estimateLabel.setAccessibilityIdentifier("export.estimate")
        cancelButton.title = localize("Cancel")
        exportButton.title = localize("Export…")
        for (button, id, action) in [(cancelButton, "export.cancel", #selector(cancelAction(_:))),
                                     (exportButton, "export.proceed", #selector(submitAction(_:)))] {
            button.font = .systemFont(ofSize: 13)
            button.bezelStyle = .rounded
            button.setAccessibilityIdentifier(id)
            button.target = self
            button.action = action
        }
        cancelButton.keyEquivalent = "\u{1b}"
        exportButton.keyEquivalent = "\r"
        cancelButton.setAccessibilityLabel(cancelButton.title)
        exportButton.setAccessibilityLabel(exportButton.title)
        for child in [titleLabel, formatLabel, sizeLabel, metadataLabel,
                      formatPopup, sizePopup, qualityRow, metadataPopup, cancelButton, exportButton] {
            root.addSubview(child)
        }
        for child in [qualityLabel, qualitySlider, qualityValue, estimateLabel] { qualityRow.addSubview(child) }
        refresh()
        observeEstimate()
    }

    func show(for window: NSWindow) {
        guard !finished, sheetWindow == nil else { return }
        _ = view
        parentWindow = window
        previousResponder = window.firstResponder
        let sheet = NSWindow(contentViewController: self)
        sheet.styleMask = [.titled]
        sheet.title = localize("Export")
        sheet.defaultButtonCell = exportButton.cell as? NSButtonCell
        sheetWindow = sheet
        window.beginSheet(sheet) { [weak self] _ in
            guard let self else { return }
            if let previous = self.previousResponder { window.makeFirstResponder(previous) }
        }
        sheet.makeFirstResponder(formatPopup)
    }

    func refresh() {
        guard isViewLoaded, !finished else { return }
        formatPopup.selectItem(at: model.format == .jpeg ? 0 : 1)
        sizePopup.removeAllItems()
        for size in ExportSize.allCases {
            let dimensions = model.dimensions(for: size)
            let prefix: String
            switch size {
            case .original: prefix = localize("Original Size")
            case .percent75: prefix = "75%"
            case .percent50: prefix = "50%"
            case .percent25: prefix = "25%"
            }
            sizePopup.addItem(withTitle: "\(prefix) · \(dimensions.width) × \(dimensions.height)")
        }
        sizePopup.selectItem(at: ExportSize.allCases.firstIndex(of: model.size) ?? 0)
        qualitySlider.integerValue = model.jpegQuality
        qualityValue.stringValue = String(model.jpegQuality)
        switch model.metadata {
        case .removeGPS: metadataPopup.selectItem(at: 0)
        case .keepAll: metadataPopup.selectItem(at: 1)
        case .removeAll: metadataPopup.selectItem(at: 2)
        }
        qualityRow.isHidden = model.format == .png
        estimateLabel.isHidden = model.format == .png
        formatPopup.nextKeyView = sizePopup
        sizePopup.nextKeyView = model.format == .png ? metadataPopup : qualitySlider
        qualitySlider.nextKeyView = metadataPopup
        metadataPopup.nextKeyView = cancelButton
        cancelButton.nextKeyView = exportButton
        updateEstimate()
        layoutControls()
    }

    private func updateEstimate() {
        guard isViewLoaded, !finished else { return }
        switch model.estimate {
        case .hidden: estimateLabel.stringValue = ""
        case .pending: estimateLabel.stringValue = localize("Estimating size…")
        case .unavailable: estimateLabel.stringValue = localize("Size estimate unavailable")
        case .bytes(let bytes):
            estimateLabel.stringValue = "\(localize("Estimated Size")): " +
                ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }

    private func observeEstimate() {
        withObservationTracking { _ = model.estimate } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.finished else { return }
                self.updateEstimate()
                self.observeEstimate()
            }
        }
    }

    private func layoutControls() {
        let width: CGFloat = 456, padding: CGFloat = 24
        let jpeg = model.format == .jpeg
        let height: CGFloat = jpeg ? 334 : 266
        view.frame.size = NSSize(width: width, height: height)
        sheetWindow?.setContentSize(view.frame.size)
        let controlX: CGFloat = 150, controlWidth = width - controlX - padding
        titleLabel.frame = NSRect(x: padding, y: height - 50, width: width - 2 * padding, height: 26)
        var y = height - 102
        func row(_ label: NSTextField, _ control: NSView) {
            label.frame = NSRect(x: padding, y: y + 5, width: 110, height: 18)
            control.frame = NSRect(x: controlX, y: y, width: controlWidth, height: 28)
            y -= 44
        }
        row(formatLabel, formatPopup)
        row(sizeLabel, sizePopup)
        if jpeg {
            qualityRow.frame = NSRect(x: padding, y: y - 24, width: width - 2 * padding, height: 52)
            qualityLabel.frame = NSRect(x: 0, y: 29, width: 110, height: 18)
            qualitySlider.frame = NSRect(x: controlX - padding, y: 24, width: controlWidth - 40, height: 28)
            qualityValue.frame = NSRect(x: width - 2 * padding - 34, y: 29, width: 34, height: 18)
            estimateLabel.frame = NSRect(x: controlX - padding, y: 0, width: controlWidth, height: 16)
            y -= 68
        }
        row(metadataLabel, metadataPopup)
        let buttonWidth: CGFloat = 88
        exportButton.frame = NSRect(x: width - padding - buttonWidth, y: 24, width: buttonWidth, height: 28)
        cancelButton.frame = NSRect(x: exportButton.frame.minX - 8 - buttonWidth, y: 24,
                                    width: buttonWidth, height: 28)
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        model.chooseFormat(sender.indexOfSelectedItem == 1 ? .png : .jpeg)
        refresh()
    }
    @objc private func sizeChanged(_ sender: NSPopUpButton) {
        guard ExportSize.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        model.chooseSize(ExportSize.allCases[sender.indexOfSelectedItem])
        refresh()
    }
    @objc private func qualityChanged(_ sender: NSSlider) {
        model.chooseJPEGQuality(sender.integerValue)
        refresh()
    }
    @objc private func metadataChanged(_ sender: NSPopUpButton) {
        let choices: [ExportMetadataPolicy] = [.removeGPS, .keepAll, .removeAll]
        guard choices.indices.contains(sender.indexOfSelectedItem) else { return }
        model.chooseMetadata(choices[sender.indexOfSelectedItem])
        refresh()
    }
    @objc private func cancelAction(_ sender: Any?) { cancel() }
    @objc private func submitAction(_ sender: Any?) { submit() }

    func cancel() {
        guard !finished else { return }
        finished = true
        model.close()
        dismissSheet()
        onCancel()
    }

    func submit() {
        guard !finished else { return }
        model.chooseFormat(formatPopup.indexOfSelectedItem == 1 ? .png : .jpeg)
        if ExportSize.allCases.indices.contains(sizePopup.indexOfSelectedItem) {
            model.chooseSize(ExportSize.allCases[sizePopup.indexOfSelectedItem])
        }
        model.chooseJPEGQuality(qualitySlider.integerValue)
        let choices: [ExportMetadataPolicy] = [.removeGPS, .keepAll, .removeAll]
        if choices.indices.contains(metadataPopup.indexOfSelectedItem) {
            model.chooseMetadata(choices[metadataPopup.indexOfSelectedItem])
        }
        guard let submission = try? model.submit() else { return }
        finished = true
        dismissSheet()
        onSubmit(submission)
    }

    private func dismissSheet() {
        if let parentWindow, let sheetWindow { parentWindow.endSheet(sheetWindow) }
        sheetWindow?.orderOut(nil)
        sheetWindow = nil
    }
}
