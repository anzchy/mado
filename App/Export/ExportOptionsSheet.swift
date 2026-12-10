import AppKit
import MadoApplication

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

    init(model: ExportOptionsModel, localize: @escaping Localize = { String(localized: String.LocalizationValue($0)) },
         onCancel: @escaping () -> Void, onSubmit: @escaping (ExportSubmission) -> Void) {
        self.model = model
        self.localize = localize
        self.onCancel = onCancel
        self.onSubmit = onSubmit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: 300)) }
    func show(for window: NSWindow) {}
    func refresh() {}
    func cancel() {}
    func submit() {}
}
