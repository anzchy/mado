import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

/// One adapter per viewer window. The model owns admission; this object owns native window effects.
@MainActor final class ViewerRecogniseTextAdapter {
    weak var controller: CanvasWindowController?
    var pasteboard: NSPasteboard = .general
    /// Tests' full override of recognition; nil uses `makeRecognitionService`.
    var recognise: (@Sendable (Data, TextRecognitionIntent) async throws -> TextRecognitionResult)?
    /// Tests hold encoding to prove a recipe change cannot send an already prepared bitmap.
    var encodeImage: @Sendable (CGImage) async throws -> Data = ViewerRecogniseTextAdapter.sourceData
    /// #689 WI-8: the engine choice (switch, consent, keys, online) behind 识别文字; tests inject in-memory ports.
    var makeRecognitionService: @MainActor () -> TextRecognitionService = {
        CloudRecognitionAppServices.recognitionService(onDevice: OnDeviceTextRecognitionProvider.recoveringInFreshProcess())
    }
    /// The table failure's explicit local-only route. Tests supply a deterministic on-device provider here.
    var makeOnDeviceService: @MainActor () -> TextRecognitionService = {
        TextRecognitionService(onDevice: OnDeviceTextRecognitionProvider.recoveringInFreshProcess())
    }
    private(set) var model: RecogniseTextModel?
    /// The last run's task, so tests can await its end; nil before the first run.
    private(set) var recognitionTask: Task<Void, Never>?
    private var overlay: RecogniseTextOverlay?
    nonisolated(unsafe) private var closeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var resizeObserver: (any NSObjectProtocol)?
    private var activeGeneration: UUID?
    private var activeCurrent: (@MainActor () -> Bool)?
    private var activeRun = UUID()
    /// Set when the window closes, cleared only by the next `start()`: "closed since the last run". Run-level checks
    /// (`isCurrent`, the focus hand-off) read this raw flag. Admission reads `isClosed` instead.
    private var closed = false
    /// Issue 728 fix1: true from willClose until the close has returned. AppKit still reports the window visible
    /// while it posts willClose, so visibility alone cannot keep admission closed during that transition.
    private var closing = false
    private var priorMinimum: NSSize?
    /// Only heights explicitly set by this adapter are undone when the panel closes.
    private var heightBeforePanelGrowth: CGFloat?
    private var lastPanelGrowthHeight: CGFloat?
    private var fittingPanel = false
    private var priorConsumeKey: ((NSEvent) -> Bool)?
    /// #687 fix r5: the notice's 5 s dismissal clock; tests replace it before the first recognition.
    var scheduleNoticeDismiss: ((TimeInterval, @escaping @MainActor () -> Void) -> Void)?
    /// #687 fix r5b (F9): posts a VoiceOver announcement; tests record it instead.
    lazy var announce: (String) -> Void = { [weak self] message in
        NSAccessibility.post(element: self?.controller?.window ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    private var announcedRun: UUID?
    /// #687 fix r5b (F11): builds the clipboard writer; tests replace it.
    var makeTextPasteboard: (NSPasteboard) -> any TextPasteboardWriting = { NativeTextPasteboard($0) }
    /// #687 fix r5b (F12): where the pointer rests, in window coordinates; tests replace it.
    var pointerLocation: (() -> NSPoint?)?
    /// The panel's Esc wrapper is installed.
    var hasPanelKeyRouting: Bool { priorConsumeKey != nil }
    var panelEditor: RecogniseTextEditor? { overlay?.panelView?.textView }
    /// #687 fix r5 (F5): the OCR editor holds an input method's marked text.
    var isComposing: Bool { panelEditor?.hasMarkedText() == true }
    /// #687 fix r5 (F6): the open panel's key views, in Tab order.
    var panelKeyViews: [NSView] {
        guard let panel = overlay?.panelView else { return [] }
        // #879: 按表格重新识别 comes before 拷贝, as in the footer.
        let table: [NSView] = panel.recogniseTableButton.isHidden ? [] : [panel.recogniseTableButton]
        return [panel.textView] + table + [panel.copyButton, panel.closeButton]
    }
    /// The viewer's trailing key views: the panel's while it is open, otherwise a success notice.
    var trailingKeyViews: [NSView] {
        let panel = panelKeyViews
        return panel.isEmpty ? (focusableNotice.map { [$0] } ?? []) : panel
    }
    /// #687 fix r5 (F6): set while the panel's own Tab hands focus to the Inspector, which preserveResponder would
    /// otherwise refuse as the opening's focus replay.
    private(set) var allowsInspectorFocus = false
    var focusableNotice: RecogniseTextNoticeView? {
        guard let notice = overlay?.noticeView, notice.kind == .success else { return nil }
        return notice
    }

    init(controller: CanvasWindowController) {
        self.controller = controller
        if let window = controller.window {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                object: window, queue: nil) { [weak self] _ in
                // NSWindow posts willClose on the main actor. Invalidate before
                // close returns so a late OCR completion cannot copy afterward.
                MainActor.assumeIsolated { self?.windowClosed() }
            }
            resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.relayout() }
            }
        }
        observeImageGeneration()
    }
    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
    }

    /// Admission's view of `closed`. Closing invalidates the adapter; issue 728: the controller and its window are
    /// reused, so once the close has finished, the window being shown again (application(_:open:) → showWindow)
    /// reopens admission. A run from before the close keeps failing `isCurrent`, because closing replaced
    /// `activeRun` and `closed` stays set until a new `start()`.
    private var isClosed: Bool { closed && (closing || controller?.window?.isVisible != true) }

    var canStart: Bool {
        guard let controller, !isClosed, controller.window != nil,
              !controller.session.isAnnotating, !controller.canvas.isHidden,
              controller.canvas.currentRecognitionInput != nil else { return false }
        return model?.isRunning != true
    }

    func start() {
        start(using: nil)
    }

    /// The table failure's separate local-text action. It never consults Cloud Recognition or a cloud key.
    func startOnDevice() {
        let local = makeOnDeviceService()
        start(using: { data, _ in try await local.recognise(data, intent: .explicit) })
    }

    /// The table run already prepared these exact pixels. Local text recognition consumes them without reopening
    /// the source or applying the recipe a second time.
    func startOnDevice(preparedImage: CGImage) {
        let local = makeOnDeviceService()
        start(using: { data, _ in try await local.recognise(data, intent: .explicit) }, preparedImage: preparedImage)
    }

    private func start(using override: (@Sendable (Data, TextRecognitionIntent) async throws -> TextRecognitionResult)?,
                       preparedImage: CGImage? = nil) {
        guard canStart, let controller, let input = controller.canvas.currentRecognitionInput else { return }
        closed = false
        let generation = controller.session.imageLoader.generation
        let presentedKey = controller.session.imageLoader.presented?.key
        let imageLoader = controller.session.imageLoader
        let encodeImage = self.encodeImage
        activeGeneration = generation
        activeRun = UUID()
        let run = activeRun
        let service = override == nil && recognise == nil ? makeRecognitionService() : nil
        let recognise = override ?? self.recognise ?? { data, intent in
            guard let service else { throw TextRecognitionError.invalidImage }
            return try await service.recognise(data, intent: intent)
        }
        let current: @MainActor () -> Bool = { [weak self, weak controller] in
            guard let self, let controller, !self.closed, !controller.session.isAnnotating,
                  controller.session.imageLoader.generation == generation,
                  controller.canvas.recognitionInputIsCurrent(input) else { return false }
            let key = controller.session.imageLoader.presented?.key
            return self.activeRun == run && key?.itemID == presentedKey?.itemID
                && key?.revision == presentedKey?.revision
        }
        activeCurrent = current
        let newModel = RecogniseTextModel(recognise: { _ in
            guard await current() else { throw CancellationError() }
            let pixels: CGImage
            if let preparedImage {
                pixels = preparedImage
            } else {
                let full = input.sourcePixelSize
                let hasCutout = !input.recipe.cutouts.isEmpty
                let needsFullResolution = hasCutout || input.decodedPixelSize != full
                let decoded = needsFullResolution
                    ? try await imageLoader.recognitionImage(maximumPixelSize: max(Int(full.width), Int(full.height)))
                    : nil
                guard await current() else { throw CancellationError() }
                if hasCutout {
                    guard let decoded, decoded.width == Int(full.width), decoded.height == Int(full.height)
                    else { throw TextRecognitionError.invalidImage }
                    pixels = try await Self.renderedSource(image: decoded, recipe: input.recipe)
                } else if let decoded,
                   (input.recipe.isIdentity ||
                    (decoded.width == Int(full.width) && decoded.height == Int(full.height))) {
                    pixels = try await Self.renderedSource(image: decoded, recipe: input.recipe)
                } else {
                    pixels = input.image
                }
            }
            guard await current() else { throw CancellationError() }
            let data = try await encodeImage(pixels)
            try Task.checkCancellation()
            guard await current() else { throw CancellationError() }
            return try await recognise(data, .explicit)
        }, pasteboard: makeTextPasteboard(pasteboard), isCurrent: { [weak self] identity in
            guard let self else { return false }
            return identity == self.activeRun && identity == run && current()
        }, onChange: { [weak self] in self?.render() })
        model?.close()
        model = newModel
        ensureOverlay()
        recognitionTask = newModel.start(Data(), identity: run)
    }

    nonisolated static func sourceData(image: CGImage) async throws -> Data {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
                throw TextRecognitionError.invalidImage
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw TextRecognitionError.invalidImage }
            try Task.checkCancellation()
            return buffer as Data
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated static func renderedSource(image: CGImage, recipe: EditRecipe) async throws -> CGImage {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try EditRecipeRenderer.render(image, recipe: recipe)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func ensureOverlay() {
        guard overlay == nil, let content = controller?.window?.contentView else { return }
        let overlay = scheduleNoticeDismiss.map { RecogniseTextOverlay(frame: content.bounds, scheduleDismiss: $0) }
            ?? RecogniseTextOverlay(frame: content.bounds)
        // #687 fix r5: removing a focused notice or panel (timer, a new run, an image change) leaves the window as
        // first responder. The Session moves to the canvas first, or preserveResponder refuses the canvas.
        overlay.handOffFocus = { [weak self] removal in
            guard let self, !self.closed, let controller = self.controller else { removal(); return }
            controller.session.updateFocus(.canvas)
            removal()
            _ = controller.window?.makeFirstResponder(controller.canvas)
        }
        // #687 fix r5b (F8): keep clear of the viewer's chrome pods. Their frames hold while the chrome auto-hides,
        // so the notice does not jump under a resting pointer when the pods come back.
        // #687 fix r5b (F10): with the Inspector shown, keep left of its column. #687 fix r6: the panel narrows to
        // the space left there, down to `RecogniseTextOverlay.columnFloor`; under that the window edge is kept.
        overlay.placement = { [weak self, weak overlay] in
            guard let overlay, let controller = self?.controller, let chrome = controller.chromeOverlay,
                  chrome.window === overlay.window else {
                return RecogniseTextPlacement(trailingEdge: nil, obstacles: [])
            }
            let column = controller.recogniseTextInspectorColumn.flatMap { frame in
                overlay.superview.map { overlay.convert(frame, from: $0) }
            }
            let trailing = column.map(\.minX).flatMap {
                $0 - overlay.bounds.minX - 40 >= RecogniseTextOverlay.columnFloor ? $0 : nil
            }
            return RecogniseTextPlacement(trailingEdge: trailing,
                obstacles: chrome.groups.map { overlay.convert($0.frame, from: chrome) })
        }
        overlay.pointerLocation = { [weak self] in self?.pointerLocation?() }
        overlay.onDismiss = { [weak self] in self?.model?.dismissNotice() }
        overlay.onNoticeChange = { [weak self] in self?.controller?.relinkRecogniseTextNotice() }
        overlay.onPanelFramePlanned = { [weak self] frame in self?.fitWindowForPanel(frame) }
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        self.overlay = overlay
    }

    /// #687 fix r5b (F10): the Inspector was shown or hidden; the notice and the panel follow its edge.
    func relayout() {
        overlay?.needsLayout = true
        overlay?.layoutSubtreeIfNeeded()
    }

    private func render() {
        guard let model else { return }
        ensureOverlay()
        guard let overlay else { return }
        if let panelText = model.panelText, let engine = model.engine {
            if overlay.panelView == nil {
                installPanelKeyRouting()
                overlay.showPanel(text: panelText, engine: RecogniseTextEngineLabel.engineName(engine),
                    reason: RecogniseTextEngineLabel.reason(model.fallbackReason),
                    onEdit: { [weak self] in self?.model?.edit($0) },
                    onCopy: { [weak self] in
                        guard self?.activeCurrent?() == true else { self?.model?.close(); return }
                        self?.model?.copyEditedText()
                        if let editor = self?.overlay?.panelView?.textView {
                            _ = self?.controller?.window?.makeFirstResponder(editor)
                        }
                    },
                    onClose: { [weak self] in self?.closePanel() },
                    // #879: Recognise Table on the image shown, which is the one this text came from: the panel closes
                    // when the viewer moves to another image. The text and the clipboard stay as they are.
                    onRecogniseTable: { [weak self] in self?.controller?.recogniseTable() })
                overlay.layoutSubtreeIfNeeded()
                if let editor = overlay.panelView?.textView { _ = controller?.window?.makeFirstResponder(editor) }
            }
            overlay.panelView?.showCopiedConfirmation(model.copiedConfirmation)
            return
        }
        restorePanelKeyRouting()
        restoreWindowMinimumIfNeeded()
        guard let notice = model.notice else { overlay.clear(); return }
        switch notice {
        case .copied(let count, let engine):
            // #687 fix r5b (F13): the interpolated form resolves the catalogue's English plural (1 character).
            let message = String(localized: "Copied \(Int64(count)) characters")
            overlay.showNotice(message: message, engine: RecogniseTextEngineLabel.engineName(engine),
                reason: RecogniseTextEngineLabel.reason(model.fallbackReason), kind: .success,
                onOpen: { [weak self] in self?.model?.openPanel() })
        case .notCopied(let count, let engine):
            overlay.showNotice(message: String(localized: "Recognised \(Int64(count)) characters · Not copied"),
                engine: RecogniseTextEngineLabel.engineName(engine),
                reason: RecogniseTextEngineLabel.reason(model.fallbackReason), kind: .success,
                onOpen: { [weak self] in self?.model?.openPanel() })
        case .noText:
            overlay.showNotice(message: String(localized: "No text found · Clipboard unchanged"),
                engine: nil, kind: .warning, onOpen: nil)
        case .clipboardMayHaveChanged:
            overlay.showNotice(message: String(localized: "Couldn't copy the text · The clipboard may have changed"),
                engine: nil, kind: .warning, onOpen: nil)
        case .failed:
            overlay.showNotice(message: String(localized: "Unable to recognise text"),
                engine: nil, kind: .warning, onOpen: nil)
        }
        overlay.layoutSubtreeIfNeeded()
        // #687 fix r5b (F9): VoiceOver hears each recognition's result once, as Annotate's showSaved does.
        if announcedRun != activeRun, let label = overlay.noticeView?.accessibilityLabel() {
            announcedRun = activeRun
            announce(label)
        }
    }

    private func fitWindowForPanel(_ frame: NSRect) {
        guard let window = controller?.window, !fittingPanel else { return }
        fittingPanel = true
        defer { fittingPanel = false }
        if priorMinimum == nil { priorMinimum = window.contentMinSize }
        guard let priorMinimum else { return }
        let current = window.contentView?.bounds.size ?? .zero
        let needed = max(340, ceil(frame.maxY) + 20)
        // A small screen cannot supply the full editor height; the overlay gives that height to the scroll view.
        let titlebar = max(0, window.frame.height - current.height)
        let screenLimit = window.screen.map { max(1, $0.visibleFrame.height - titlebar) } ?? needed
        let attainable = min(needed, max(current.height, screenLimit))
        window.contentMinSize = NSSize(width: priorMinimum.width, height: max(priorMinimum.height, attainable))
        if current.height < attainable {
            if heightBeforePanelGrowth == nil { heightBeforePanelGrowth = current.height }
            window.setContentSize(NSSize(width: current.width, height: attainable))
            lastPanelGrowthHeight = window.contentView?.bounds.height ?? attainable
        }
    }
    private func restoreWindowMinimumIfNeeded() {
        guard let window = controller?.window, let priorMinimum else { return }
        // Resizing to undo our growth posts didResize while the panel can still exist.
        // Do not let that callback immediately grow the window again.
        let wasFittingPanel = fittingPanel
        fittingPanel = true
        defer { fittingPanel = wasFittingPanel }
        window.contentMinSize = priorMinimum
        self.priorMinimum = nil
        if let heightBeforePanelGrowth, let lastPanelGrowthHeight,
           let current = window.contentView?.bounds.size,
           abs(current.height - lastPanelGrowthHeight) < 1 {
            window.setContentSize(NSSize(width: current.width, height: heightBeforePanelGrowth))
        }
        heightBeforePanelGrowth = nil
        lastPanelGrowthHeight = nil
    }
    func closePanel() {
        restorePanelKeyRouting()
        model?.closePanel()
        restoreWindowMinimumIfNeeded()
        if let controller {
            controller.session.updateFocus(.canvas)
            _ = controller.window?.makeFirstResponder(controller.canvas)
        }
    }
    /// A mode switch ends the explicit OCR run and releases its editor and key wrapper.
    func leaveForAnnotate() {
        activeRun = UUID()
        restorePanelKeyRouting()
        model?.close()
        overlay?.clear()
        restoreWindowMinimumIfNeeded()
        if let controller {
            controller.session.updateFocus(.canvas)
            _ = controller.window?.makeFirstResponder(controller.canvas)
        }
    }
    private func windowClosed() {
        restorePanelKeyRouting()
        restoreWindowMinimumIfNeeded()
        closed = true
        // NSWindow.close posts willClose synchronously on the main actor; this hop runs after close has returned.
        closing = true
        Task { @MainActor [weak self] in self?.closing = false }
        activeRun = UUID()
        model?.close()
        overlay?.clear()
        overlay?.removeFromSuperview(); overlay = nil
    }

    private func installPanelKeyRouting() {
        guard priorConsumeKey == nil, let window = controller?.window as? CommandWindow else { return }
        let previous = window.consumeKey
        priorConsumeKey = previous ?? { _ in false }
        window.consumeKey = { [weak self] event in
            guard let self, self.overlay?.panelView != nil else { return previous?(event) ?? false }
            // #687 fix r5 (F5, review M4): while the focused text input composes (the OCR editor or any other field),
            // every key goes to the input method first.
            if (self.controller?.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
            let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            if event.characters == "\u{1b}", plain {
                _ = self.controller?.routeTextEscape()
                return true
            }
            if event.keyCode == 48, plain, self.routePanelTab(reverse: event.modifierFlags.contains(.shift)) { return true }
            return previous?(event) ?? false
        }
    }

    /// #687 fix r5 (F6): editor → 拷贝 → 关闭 → Inspector (when shown) or canvas; Shift-Tab walks back. Shift-Tab
    /// from the editor leaves for the previous key view (the last viewer control). Tab in the editor moves focus
    /// rather than typing a tab: the recognised text is plain and single-purpose.
    private func routePanelTab(reverse: Bool) -> Bool {
        guard let controller, let window = controller.window, let panel = overlay?.panelView else { return false }
        let ring = panelKeyViews
        let responder = window.firstResponder as? NSView
        if let responder, let index = ring.firstIndex(where: { $0 === responder }) {
            if reverse {
                if index > 0 { _ = window.makeFirstResponder(ring[index - 1]) } else { window.selectKeyView(preceding: panel.textView) }
            } else if index < ring.count - 1 {
                _ = window.makeFirstResponder(ring[index + 1])
            } else if !focusInspector() {
                controller.session.updateFocus(.canvas)
                _ = window.makeFirstResponder(controller.canvas)
            }
            return true
        }
        guard controller.recogniseTextInspectorFocused else { return false }
        if reverse {
            _ = window.makeFirstResponder(panel.closeButton)
        } else {
            controller.session.updateFocus(.canvas)
            _ = window.makeFirstResponder(controller.canvas)
        }
        return true
    }
    private func focusInspector() -> Bool {
        allowsInspectorFocus = true
        defer { allowsInspectorFocus = false }
        return controller?.focusInspectorFromRecogniseText() == true
    }

    private func restorePanelKeyRouting() {
        guard let priorConsumeKey else { return }
        (controller?.window as? CommandWindow)?.consumeKey = priorConsumeKey
        self.priorConsumeKey = nil
    }

    private func observeImageGeneration() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.imageLoader.generation
            _ = controller.session.editRecipe
            _ = controller.session.recognitionInputEpoch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.activeGeneration != nil && self.activeCurrent?() != true {
                    self.activeRun = UUID()
                    self.restorePanelKeyRouting()
                    self.model?.close()
                    self.overlay?.clear()
                    self.restoreWindowMinimumIfNeeded()
                    self.activeGeneration = nil
                    self.activeCurrent = nil
                }
                self.observeImageGeneration()
            }
        }
    }
}

extension CanvasWindowController {
    var canRecogniseTextFromMenu: Bool { recogniseTextAdapter.canStart }
    func recogniseText() { recogniseTextAdapter.start() }
}
