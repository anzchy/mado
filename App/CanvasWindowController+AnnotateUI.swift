import AppKit
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

/// Page 39's views while Annotate Mode is on (#690 WI-6). The strip and the overlay live for the whole mode; the
/// Result HUD comes and goes (#1221, #1222). Unsaved marks are asked about by the shared departure alert (#1065).
/// i694-fix1: re-judges an annotate-on-show intent refused by ⌘E admission when a sheet ends, the first responder
/// changes or the window updates, until the intent enters or ends.
@MainActor final class AnnotateAdmissionWatch {
    let id: UUID
    var observers: [NSObjectProtocol] = []
    var responder: NSKeyValueObservation?
    init(id: UUID) { self.id = id }
    func end() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        responder?.invalidate()
        responder = nil
    }
}

struct AnnotateWindowViews {
    /// i694-fix1: the admission watch of a refused annotate-on-show intent.
    var admissionWatch: AnnotateAdmissionWatch?
    var strip: AnnotateStripView?
    var overlay: AnnotationOverlayView?
    /// #693: 遮挡's options beside the strip, shown while the redaction tool is chosen.
    var redactionOptions: AnnotateRedactionOptionsView?
    /// #693: the original is decoded once for the redaction patches, the first time a redaction is drawn.
    var redactionSourceRequested = false
    /// The chrome's own hidden state before the mode stepped it aside.
    var chromeWasHidden: Bool?
    /// Names this window saved in the folder; the scan may not have seen them yet.
    var savedNames: [String] = []
    /// #1221: the running copy; ends with the mode.
    var busy: AnnotateBusyOperation?
    /// #1221: the Result HUD over the image area and the timer that removes it. #1222: also the save HUD on the viewer
    /// after a save that left the mode (shown after the views were torn down).
    var resultHUD: AnnotateResultHUD?
    var resultHUDTimer: AnnotateFeedbackTimer?
    /// #1221 fix1 M1: an expired HUD during its 0.15 s fade-out; a new HUD, a failure or leaving removes it at once.
    weak var fadingResultHUD: AnnotateResultHUD?
    /// #1221 fix1 F1: a copy failure waiting for an open leave prompt's answer.
    var heldCopyFailure: AnnotatedCopyError?
    /// #1222: the save HUD's life (its file, placement, 3 s and watches), also while it waits for the next image.
    var savedLife: AnnotateSavedHUDLife?
    /// #1223: the access 存储's title last read for this mode's file; nil until read, or when it cannot be read.
    var saveAccess: AnnotatedCopyAccess?
    /// #1223: the latest ask for `saveAccess`; an answer to an older ask is ignored.
    var saveAccessAsk = 0
    /// #1223: what 存储's title shows; kept while a save runs (OQ-2).
    var saveOpensPanel = false
}

/// The window's surfaces: the shared departure alert on this window (#1065) and the viewer's 「已存储为」 top bar for
/// Export and Save Copy. An Annotated Copy's result is the save Result HUD (#1222). The save panel and the failure
/// alert stay native (`AlertAnnotateUI`).
@MainActor final class InWindowAnnotateUI: AnnotateNativeUI {
    private weak var controller: CanvasWindowController?
    private let native = AlertAnnotateUI()

    init(controller: CanvasWindowController) { self.controller = controller }

    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?,
                    answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        guard let controller else {
            native.askToLeave(prompt, window: window, answer: answer)
            return
        }
        controller.presentEditDepartureAlert(prompt, answer: answer)
    }

    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL? {
        await native.chooseSaveLocation(folder: folder, name: name, type: type, window: window)
    }

    /// The viewer's top bar (Export, Save Copy), plus the VoiceOver announcement the native surface posts.
    func showSaved(_ url: URL, window: NSWindow?) {
        native.showSaved(url, window: window)
        controller?.showViewerSavedConfirmation(url)
    }

    /// #1222: the save Result HUD announces the copy itself, once; nothing else is said or shown here.
    func annotatedCopySaved(_ url: URL, window: NSWindow?) {}

    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?) {
        native.showSaveFailure(error, window: window)
    }

    func showCopyFailure(_ error: AnnotatedCopyError, window: NSWindow?) {
        native.showCopyFailure(error, window: window)
    }

    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL? {
        await native.regrantFolder(folder, purpose: purpose, window: window)
    }
}

extension CanvasWindowController {
    /// Page 39: the fit gives up 64 pt on the right (strip 48 + 12 to the edge + 4).
    static let annotateStripReserve: CGFloat = 64

    /// The departure alert is up: keys, menus and the canvas wait for its answer.
    var departureAlertShown: Bool { editState.prompting || editState.departing }

    /// #1236 fix1: the one way page 39's views (the overlay and its accessibility actions, the redaction options and
    /// the strip) change the marks, the tool or the mode. While a departure asks or its 保存副本 runs nothing changes;
    /// the views are put back to the Session's state (an option shows the style it had).
    private func changeAnnotations(_ change: () -> Void) {
        guard !departureAlertShown else {
            syncAnnotateUI()
            return
        }
        change()
        syncAnnotateUI()
    }

    /// Keeps page 39's views in step with the Session: installs them on entering, refreshes the strip and the
    /// marks, removes a save HUD whose document changed (#1222), and tears everything down on leaving.
    func syncAnnotateUI() {
        guard let state = session.annotateMode else {
            tearDownAnnotateUI()
            return
        }
        guard let content = window?.contentView else { return }
        if annotateViews.strip == nil { installAnnotateUI(in: content) }
        // #1236: a departure (its prompt, or the 保存副本 it started) holds the canvas: no mark is drawn under it.
        if let overlay = annotateViews.overlay, overlay.isActive == departureAlertShown {
            if departureAlertShown { overlay.cancelDrag() }
            overlay.isActive = !departureAlertShown
        }
        annotateViews.overlay?.marks = state.document.marks
        annotateViews.overlay?.selectedMark = state.selectedMark
        annotateViews.overlay?.tool = state.tool
        annotateViews.overlay?.redactionStyle = state.redactionStyle
        annotateViews.overlay?.crop = state.document.crop
        annotateViews.overlay?.pendingCrop = state.pendingCrop
        if let options = annotateViews.redactionOptions {
            options.isHidden = state.tool != .redact
            // #1236 fix1: held by a departure, the options look as they do when disabled.
            for control: NSControl in [options.mosaicButton, options.solidButton, options.slider] {
                control.isEnabled = !departureAlertShown
            }
            let selected = state.selectedMark.flatMap { state.document.marks.indices.contains($0) ? state.document.marks[$0] : nil }
            let shown = selected?.redaction ?? state.redactionStyle
            if options.style != shown { options.update(shown) }
        }
        if state.document.marks.contains(where: { $0.kind == .redaction }) { loadAnnotateRedactionSource() }
        updateAnnotateStrip(state)
        removeStaleAnnotateSavedHUD(revision: state.document.revision)
        showHeldAnnotateCopyFailure()
    }

    private func updateAnnotateStrip(_ state: AnnotateModeState) {
        // #1223: the title follows the save's own rule, except while a save runs (its frame and title stay).
        if !annotateSaveRunning { annotateViews.saveOpensPanel = state.saveOpensPanel(access: annotateViews.saveAccess) }
        // #1236 fix1: held by a departure, Undo, Redo, 拷贝 and 存储 look disabled (the tools and 完成 have no such look).
        let held = departureAlertShown
        annotateViews.strip?.update(AnnotateStripState(tool: state.tool, canUndo: !held && state.document.canUndo,
            canRedo: !held && state.document.canRedo,
            // #1222: 存储 keeps its look while its save runs.
            canSave: !held && (session.canSaveAnnotatedCopy || annotatePendingText || annotateViews.busy?.action == .save),
            canCopy: !held && state.fileURL != nil, busy: annotateStripBusy, saveOpensPanel: annotateViews.saveOpensPanel))
    }

    private func installAnnotateUI(in content: NSView) {
        // #1222: a viewer save HUD goes when the mode is entered.
        removeAnnotateResultHUD()
        let overlay = AnnotationOverlayView(frame: content.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.isActive = true
        overlay.onAddMark = { [weak self] mark in
            self?.changeAnnotations { self?.session.addAnnotationMark(mark) }
        }
        overlay.onSelect = { [weak self] index in
            self?.changeAnnotations { self?.session.selectAnnotationMark(index) }
        }
        overlay.onReplace = { [weak self] index, mark in
            self?.changeAnnotations { self?.session.replaceAnnotationMark(at: index, with: mark) }
        }
        // #692 fix r1: VoiceOver's 删除 on a mark, as select + ⌫ (undoable). Ignored while typing or dragging, when the
        // indices are about to change.
        overlay.onDelete = { [weak self, weak overlay] index in
            guard let self, let overlay, !overlay.isEditingText, !overlay.isDragging else { return }
            self.changeAnnotations {
                self.session.selectAnnotationMark(index)
                self.session.deleteSelectedAnnotation()
            }
        }
        // #692 fix r1: 存储 follows ⌘S while the text is typed.
        overlay.onTextChange = { [weak self] in self?.syncAnnotateUI() }
        overlay.onCommitText = { [weak self] index, text, origin, style in
            guard let self else { return }
            // A departure commits typed text before it asks, so none is typed while it holds.
            self.changeAnnotations {
                self.session.commitAnnotationText(text, at: origin, editing: index, style: style)
                // The keys go back to the canvas, so the next Esc and letters act on Annotate Mode again.
                self.applyFocus(.canvas)
            }
        }
        // #693: the crop tool proposes a crop; Return, 完成 or another tool applies it.
        overlay.onCropChange = { [weak self] rect in
            self?.changeAnnotations { self?.session.setPendingCrop(rect) }
        }
        content.addSubview(overlay)
        let strip = AnnotateStripView(frame: .zero)
        strip.onAction = { [weak self] action in self?.changeAnnotations { self?.performAnnotateStripAction(action) } }
        content.addSubview(strip)
        let options = AnnotateRedactionOptionsView()
        options.strip = strip
        options.isHidden = true
        options.onChange = { [weak self] style in
            guard let self else { return }
            self.changeAnnotations {
                self.session.setRedactionStyle(style)
                // opus M1: the keys go back to the canvas after a style choice, so M, C, ⌫ and ⌘Z act on Annotate Mode.
                self.applyFocus(.canvas)
            }
        }
        content.addSubview(options)
        annotateViews.overlay = overlay
        annotateViews.strip = strip
        annotateViews.redactionOptions = options
        annotateViews.chromeWasHidden = chromeOverlay.isHidden
        chromeOverlay.isHidden = true
        canvas.trailingReserve = Self.annotateStripReserve
        annotateBackdropChanged(canvas.backdropFrame)
        askAnnotateSaveAccess()
    }

    private func tearDownAnnotateUI() {
        guard annotateViews.strip != nil || annotateViews.overlay != nil else { return }
        // #1221: the copy's busy state and its HUD end with the mode.
        endAnnotateFeedback()
        for view: NSView? in [annotateViews.overlay, annotateViews.strip, annotateViews.redactionOptions] {
            view?.removeFromSuperview()
        }
        let chromeWasHidden = annotateViews.chromeWasHidden
        annotateViews = AnnotateWindowViews(savedNames: annotateViews.savedNames)
        if let chromeWasHidden { chromeOverlay.isHidden = chromeWasHidden }
        canvas.trailingReserve = 0
    }

    /// The overlay draws in the canvas's coordinates.
    func annotateBackdropChanged(_ frame: CanvasBackdropFrame) {
        guard let overlay = annotateViews.overlay else { return }
        overlay.transform = frame.transform
        overlay.imageSize = frame.sourceSize
    }

    private func performAnnotateStripAction(_ action: AnnotateStripAction) {
        // #1221: while a copy runs, 拷贝, 存储 and 完成 are dropped before anything changes (no typed text committed).
        // #1236: a departure that asks or saves holds the strip (`changeAnnotations`).
        switch action {
        case .copy, .save, .done: if annotateBusy { return }
        case .tool, .undo, .redo: break
        }
        // #1220 fix1: 完成 commits typed text only past leaveAnnotateMode's busy/pending guard, so a refused click
        // changes nothing; the other actions keep committing first.
        if action != .done { commitAnnotateText() }
        switch action {
        case .tool(let tool): session.selectAnnotateTool(tool)
        case .undo: session.undoAnnotation()
        case .redo: session.redoAnnotation()
        case .copy: copy(nil)
        case .save: saveAnnotatedCopy()
        // #1220: 完成 leaves in one click. The leave applies a pending crop first (requestLeaveAnnotateMode) and asks
        // about unsaved changes; a click while a leave or a save is pending is refused before anything changes.
        case .done: leaveAnnotateMode(.escape, proceed: {})
        }
        syncAnnotateUI()
    }

    /// ←/→/↑/↓ move the selected mark inside the image.
    func nudgeAnnotation(dx: Int, dy: Int) {
        session.nudgeSelectedAnnotation(dx: dx, dy: dy, imageSize: canvas.backdropFrame.sourceSize)
    }

    /// Remembers a saved name in the original's folder for the next copy's planned name.
    func annotateRecordSaved(_ url: URL) {
        guard let source = session.annotateMode?.fileURL,
              url.deletingLastPathComponent().standardizedFileURL.path
                == source.deletingLastPathComponent().standardizedFileURL.path else { return }
        annotateViews.savedNames.append(url.lastPathComponent)
    }

    /// The Session also leaves Annotate Mode on its own (a failed image, a folder change); the views follow.
    func observeAnnotateMode() {
        withObservationTracking {
            _ = session.annotateMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncAnnotateUI()
                self?.observeAnnotateMode()
            }
        }
    }
}

/// #1223 (P7-11, EDIT-08): 存储 reads 「存储…」 when a save started now would open the save panel. The title asks the
/// save's own rule (`AnnotateModeState.saveOpensPanel` → `AnnotatedCopyPlan.destination`) with the access last read for
/// this mode's file. It reads on entering, when a save ends, and when the window becomes key (OQ-1); no polling. The read
/// opens nothing, decodes nothing and writes nothing; an answer for an older ask, another session or another file is
/// dropped. While a save runs the title and frame stay (OQ-2); the answer kept then shows when the save ends.
extension CanvasWindowController {
    /// The access the save itself uses for a covering root (or none).
    nonisolated static func annotatedCopyAccess(_ root: AccessRootID?) -> AnnotatedCopyAccess {
        root == nil ? .fileGrant : .accessRoot
    }

    /// A save runs (its panel may be open): the title and its frame stay.
    var annotateSaveRunning: Bool {
        session.annotateMode?.isSaving == true || annotateViews.busy?.action == .save
    }

    func askAnnotateSaveAccess() {
        guard let strip = annotateViews.strip, let source = session.annotateMode?.fileURL else { return }
        annotateViews.saveAccessAsk += 1
        let ask = annotateViews.saveAccessAsk
        let read = annotateSaveAccessRead ?? { [weak self] url in await self?.readAnnotateSaveAccess(url) }
        Task { @MainActor [weak self] in
            let access = await read(source)
            guard let self, self.annotateViews.strip === strip, self.annotateViews.saveAccessAsk == ask,
                  let state = self.session.annotateMode, state.fileURL == source else { return }
            // Kept while a save runs and shown when it ends (OQ-2); the save's end also asks again.
            self.annotateViews.saveAccess = access
            // Only the strip: the answer changes nothing else (no source read, HUD or held failure).
            self.updateAnnotateStrip(state)
        }
    }

    /// The covering root, as the save looks it up; nil when the access services cannot be read (存储, OQ-3).
    private func readAnnotateSaveAccess(_ source: URL) async -> AnnotatedCopyAccess? {
        guard let services = try? await accessServices.value else { return nil }
        return Self.annotatedCopyAccess(await services.files.rootCovering(source))
    }

    /// A grant may have changed while the window was in the background (this or another window, Finder).
    func windowDidBecomeKey(_ notification: Notification) {
        guard session.isAnnotating else { return }
        askAnnotateSaveAccess()
    }
}
