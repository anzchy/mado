import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI

/// The only retained recognition result belongs to the current viewer item.
@MainActor final class ViewerSelectTextAdapter {
    weak var controller: CanvasWindowController?
    var pasteboard: NSPasteboard = .general
    var makeTextPasteboard: (NSPasteboard) -> any TextPasteboardWriting = { NativeTextPasteboard($0) }
    var recognise: @Sendable (Data, TextRecognitionIntent) async throws -> TextRecognitionResult = { data, intent in
        try await TextRecognitionService(onDevice: OnDeviceTextRecognitionProvider.recoveringInFreshProcess()).recognise(data, intent: intent)
    }
    let selection = ImageTextSelection()
    private var overlay: ImageTextSelectionOverlay?
    private var task: Task<Void, Never>?
    /// The scheduled or running automatic pass, for tests that must wait on it (#1050).
    var recognitionTask: Task<Void, Never>? { task }
    private var recognitionStarted = false
    private var activeGeneration: UUID?
    private var activeItem: ItemID?
    private var completedGeneration: UUID?
    private var run = UUID()
    private var closed = false
    /// The session's recognition epoch this adapter last acted on. A different epoch means a draft (or a mode round
    /// trip) happened since, even one that opened and ended before any observer ran (#1050 fix3).
    private var handledEpoch: UInt64 = 0
    nonisolated(unsafe) private var closeObserver: (any NSObjectProtocol)?

    init(controller: CanvasWindowController) {
        self.controller = controller
        handledEpoch = controller.session.recognitionInputEpoch
        if let window = controller.window {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowClosed() }
            }
        }
        observeAnnotateMode()
        observeImageGeneration()
        observePhase()
        observeCropDraft()
    }
    deinit { if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) } }

    var hasSelection: Bool {
        selection.selectedText != nil && !closed && controller?.session.isAnnotating != true && !cropDraftHolds &&
            epochHandled
    }
    /// False from the moment the epoch moves until the adapter has cleared what belonged to the older epoch.
    private var epochHandled: Bool { controller?.session.recognitionInputEpoch == handledEpoch }
    /// Retires the pass, lines and selection of an older epoch once; true when it did.
    @discardableResult private func retireOlderEpoch() -> Bool {
        guard let epoch = controller?.session.recognitionInputEpoch, epoch != handledEpoch else { return false }
        handledEpoch = epoch
        cancel()
        return true
    }
    /// #1050: an open Crop draft holds the shown image. No pass starts, no result is installed and no text is
    /// selected or copied while it is open; the session's epoch, bumped when a draft opens, retires earlier passes.
    private var cropDraftHolds: Bool { controller?.session.hasCropDraft != false }
    private func admits(epoch: UInt64) -> Bool {
        guard let session = controller?.session else { return false }
        return !session.hasCropDraft && session.recognitionInputEpoch == epoch
    }
    func copy() -> Bool {
        guard hasSelection, let text = selection.selectedText else { return false }
        return makeTextPasteboard(pasteboard).copyText(text) == .copied
    }
    func press(_ point: CGPoint) -> Bool {
        guard isEligible else { clearSelection(); return false }
        let hit = selection.begin(at: point)
        overlay?.needsDisplay = true
        return hit
    }
    func drag(_ point: CGPoint) { selection.drag(to: point); overlay?.needsDisplay = true }
    func release() { overlay?.needsDisplay = true }
    func pointer(_ point: CGPoint) -> Bool { isEligible && selection.containsLine(at: point) }
    func escape() -> Bool {
        guard hasSelection else { return false }
        clearSelection()
        return true
    }
    private func clearSelection() { selection.clear(); overlay?.needsDisplay = true }
    private var isEligible: Bool {
        guard let controller else { return false }
        return !closed && !controller.session.isAnnotating && !cropDraftHolds && epochHandled &&
            !controller.canvas.isHidden &&
            !controller.gridShellVisible &&
            controller.canvas.backdropFrame.image != nil && controller.session.imageLoader.presented != nil
    }

    func backdropChanged(_ frame: CanvasBackdropFrame) {
        guard let controller else { return }
        retireOlderEpoch()
        selection.geometry = ImageTextGeometry(transform: frame.transform, imageSize: frame.sourceSize)
        overlay?.needsDisplay = true
        let generation = controller.session.imageLoader.generation
        let item = controller.session.imageLoader.presented?.key.itemID
        guard frame.image != nil, item != nil, !controller.session.isAnnotating, !closed, !cropDraftHolds,
              !controller.canvas.isHidden, !controller.gridShellVisible else { cancel(); return }
        if activeGeneration != generation || activeItem != item {
            if activeGeneration != nil || activeItem != nil { cancel() }
            activeGeneration = generation
            activeItem = item
        }
        guard completedGeneration != generation else { return }
        if task != nil {
            guard !recognitionStarted else { return }
            run = UUID()
            task?.cancel()
            task = nil
        }
        let thisRun = run
        let epoch = controller.session.recognitionInputEpoch
        task = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, self.run == thisRun,
                  let controller = self.controller,
                  controller.session.imageLoader.generation == generation,
                  controller.session.imageLoader.presented?.key.itemID == item,
                  !controller.session.isAnnotating, self.admits(epoch: epoch),
                  controller.session.imageLoader.phase == .settled ||
                    controller.session.imageLoader.phase == .detailLimited,
                  // A recipe still being drawn (after Accept) shows older pixels; its backdrop schedules again.
                  let image = controller.canvas.currentRecognitionInput?.image else {
                if self?.run == thisRun { self?.task = nil }
                return
            }
            self.recognitionStarted = true
            do {
                let data = try await ViewerRecogniseTextAdapter.sourceData(image: image)
                try Task.checkCancellation()
                let result = try await self.recognise(data, .selectOnImage)
                guard !Task.isCancelled, self.run == thisRun,
                      controller.session.imageLoader.generation == generation,
                      controller.session.imageLoader.presented?.key.itemID == item,
                      !controller.session.isAnnotating, self.admits(epoch: epoch) else {
                    if self.run == thisRun { self.task = nil }
                    return
                }
                self.selection.lines = result.lines
                self.completedGeneration = generation
                if !result.lines.isEmpty { self.ensureOverlay() }
                self.overlay?.needsDisplay = true
            } catch {
                if !Task.isCancelled, self.run == thisRun, self.admits(epoch: epoch),
                   controller.session.imageLoader.generation == generation,
                   controller.session.imageLoader.presented?.key.itemID == item {
                    self.completedGeneration = generation
                }
            }
            if self.run == thisRun { self.task = nil; self.recognitionStarted = false }
        }
    }

    func cancel() {
        run = UUID()
        task?.cancel(); task = nil
        recognitionStarted = false
        activeGeneration = nil; activeItem = nil
        completedGeneration = nil
        selection.lines = []
        overlay?.needsDisplay = true
    }
    private func ensureOverlay() {
        guard overlay == nil, let canvas = controller?.canvas else { return }
        let view = ImageTextSelectionOverlay(frame: canvas.bounds)
        view.autoresizingMask = [.width, .height]
        view.selection = selection
        canvas.addSubview(view)
        overlay = view
    }
    private func windowClosed() {
        closed = true
        cancel()
        overlay?.removeFromSuperview(); overlay = nil
    }
    private func observeAnnotateMode() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.isAnnotating
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.controller?.session.isAnnotating == true { self.cancel() }
                else if let controller = self.controller { self.backdropChanged(controller.canvas.backdropFrame) }
                self.observeAnnotateMode()
            }
        }
    }
    private func observeImageGeneration() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.imageLoader.generation
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.activeGeneration != self.controller?.session.imageLoader.generation { self.cancel() }
                self.observeImageGeneration()
            }
        }
    }
    /// Opening a draft cancels any pass and clears lines and selection; ending it starts recognition again, as after a
    /// fresh image, on the recipe now shown. The epoch decides, so a draft that opened and ended before this ran is
    /// handled too; a later event with the same epoch does nothing twice.
    private func observeCropDraft() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.hasCropDraft
            _ = controller.session.recognitionInputEpoch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let controller = self.controller else { return }
                // #1050 audit r3 M3: with no draft open, always ask again for the frame now shown. `backdropChanged`
                // is idempotent (a finished image, a started pass), so no remembered flag decides whether it runs.
                if controller.session.hasCropDraft {
                    _ = self.retireOlderEpoch()
                    self.cancel()
                } else {
                    self.backdropChanged(controller.canvas.backdropFrame)
                }
                self.observeCropDraft()
            }
        }
    }
    private func observePhase() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.imageLoader.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let controller = self.controller else { return }
                if controller.session.imageLoader.phase == .settled ||
                    controller.session.imageLoader.phase == .detailLimited {
                    self.backdropChanged(controller.canvas.backdropFrame)
                }
                self.observePhase()
            }
        }
    }
}

extension CanvasWindowController {
    /// Keep the panel and direct image selection in one Esc step on both menu and key routes.
    func routeTextEscape() -> Bool {
        guard recogniseTextAdapter.panelEditor != nil else { return selectTextAdapter.escape() }
        _ = selectTextAdapter.escape()
        recogniseTextAdapter.closePanel()
        return true
    }
}

extension CanvasWindowController {
    func installSelectTextInput() {
        canvas.onTextPress = { [weak self] in self?.selectTextAdapter.press($0) ?? false }
        canvas.onTextDrag = { [weak self] in self?.selectTextAdapter.drag($0) }
        canvas.onTextRelease = { [weak self] in self?.selectTextAdapter.release() }
        canvas.onTextPointer = { [weak self] in self?.selectTextAdapter.pointer($0) ?? false }
        canvas.onTextEscape = { [weak self] in self?.selectTextAdapter.escape() ?? false }
        canvas.onCopyAction = { [weak self] in
            guard let self else { return }
            if !self.selectTextAdapter.copy() { self.copy(nil) }
        }
        canvas.onCanCopy = { [weak self] item in
            guard let self else { return false }
            return self.selectTextAdapter.hasSelection || self.validateMenuItem(item)
        }
    }
}
