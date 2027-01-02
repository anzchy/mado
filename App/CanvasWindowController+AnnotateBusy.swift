import AppKit
import MadoCore
import MadoApplication
import MadoMacUI
import MadoInfrastructure

/// #1221: one scheduled action of the feedback clock; cancelling it stops it from running.
@MainActor final class AnnotateFeedbackTimer {
    private(set) var isCancelled = false
    /// The real clock's sleeping task; cancelling the timer ends it too (fix1 sweep).
    var task: Task<Void, Never>?
    func cancel() {
        isCancelled = true
        task?.cancel()
    }
}

/// #1221: the time the busy look (0.3 s) and the Result HUD (1.2 s; 3 s for a save, #1222) are counted on; tests advance
/// it by hand.
@MainActor protocol AnnotateFeedbackClock: AnyObject {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer
}

/// #1221: real time on the main actor.
@MainActor final class MainQueueFeedbackClock: AnnotateFeedbackClock {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer {
        let timer = AnnotateFeedbackTimer()
        // The task holds the timer until it ends, as before: an unreferenced timer still fires.
        timer.task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !timer.isCancelled else { return }
            action()
        }
        return timer
    }
}

/// #1221: the window's one running action with a busy look (copy; #1222: save). It belongs to one Annotate Mode
/// session: leaving drops it with the rest of `annotateViews`, so a result that arrives later finds another operation
/// (or none) and is dropped.
@MainActor final class AnnotateBusyOperation {
    let action: AnnotateBusyAction
    /// Past 0.3 s the button shows the spinner until the end.
    var showsSpinner = false
    var spinnerTimer: AnnotateFeedbackTimer?
    /// fix1 M2: the render; cancelled when the operation ends early, so the decode and its file lease stop too.
    var task: Task<Void, Never>?
    init(action: AnnotateBusyAction) { self.action = action }
}

/// #1222: one save HUD's life: the file it names, where it shows, its 3 s counted from the write, and what removes it.
/// A save that left Annotate Mode for another image holds the HUD back (`awaitingImage`) for the one open request the
/// leave let go on (`request`), until that request's image shows (fix1 F1).
@MainActor final class AnnotateSavedHUDLife {
    let url: URL
    let placement: AnnotateResultHUD.Placement
    /// The 3 s from the write have passed; a hold released now removes the HUD at once (OQ-2).
    var expired = false
    /// The image generation the save left; the held-back HUD waits for the request's own load (OQ-4).
    var awaitingImage: UUID?
    /// fix1 F1: the window's input request when the leave went on; another open request ends it, and the HUD with it.
    var request: AccessOperation?
    /// fix1 F1, fix1b: the load the request's own open started (claimed in `annotateInputImageOpens`): the image the
    /// HUD belongs to. Any other load first (browsing, another open), or after it, drops the HUD.
    var claimed: UUID?
    /// fix1b: the File Preview Set shown when the leave went on; a step in it is browsing, not the request's open.
    var setAtLeave: FilePreviewSet?
    /// The document the HUD reported; any change to it removes the HUD (Annotate Mode only).
    var revision: Int?
    var observers: [NSObjectProtocol] = []
    /// Ends the viewer watches; an observation that fires later finds the life ended and does nothing.
    private(set) var ended = false
    init(url: URL, placement: AnnotateResultHUD.Placement) {
        self.url = url
        self.placement = placement
    }
    func end() {
        ended = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }
}

/// #1221 (P7-11, EDIT-07, EDIT-08): 拷贝's busy state and Result HUD. #1222: 存储's busy state and its Result HUD, in
/// Annotate Mode and on the viewer after a save that left it.
extension CanvasWindowController {
    /// After a click the spinner waits this long; a copy or a save that ends sooner never shows it.
    static let annotateBusyDelay: TimeInterval = 0.3

    /// A copy or a save runs: 拷贝, 存储, 完成, ⌘C, ⌘S and Esc are dropped from the click on, not queued. Drawing,
    /// editing, undo, redo, tools and typing go on; closing the window and changing the image are not blocked by a copy
    /// (a save refuses a leave, as before).
    var annotateBusy: Bool { annotateViews.busy != nil }

    /// 拷贝, ⌘C and Edit › Copy. The marks and crop are taken at the click (a pending crop is applied first, so the copy
    /// is the crop the window shows); the clipboard is written only once the image is ready, and ✓ shows only after
    /// the write succeeded.
    func copyAnnotatedImage() {
        guard !annotateBusy else { return }
        // #693: a pending crop is applied first.
        if session.applyPendingCrop() { syncAnnotateUI() }
        guard let state = session.annotateMode, let source = state.fileURL else { return }
        let marks = state.document.marks, crop = state.document.crop
        let operation = AnnotateBusyOperation(action: .copy)
        annotateViews.busy = operation
        startAnnotateSpinner(operation)
        let render = annotateCopyRender ?? { [weak self] source, marks, crop in
            guard let self else { return .failure(.accessLost) }
            return await self.renderAnnotatedCopy(source, marks: marks, crop: crop)
        }
        let encoder = annotateClipboardEncoder
        let encode = annotateCopyEncode ?? { image, limit in await encoder.payload(for: image, limit: limit) }
        let limit = annotateClipboardLimit
        operation.task = Task { [weak self] in
            let rendered = await render(source, marks, crop)
            // A cancelled render shows nothing (fix1 M2).
            guard !Task.isCancelled else { return }
            let result: Result<AnnotatedCopyClipboardPayload, AnnotatedCopyError>
            switch rendered {
            case .success(let image):
                // #1237: encoded before the clipboard is touched; one that cannot fit leaves the old content alone.
                let payload = await encode(image, limit)
                guard !Task.isCancelled else { return }
                result = payload.map { .success($0) } ?? .failure(.clipboardRefused)
            case .failure(let error):
                result = .failure(error)
            }
            self?.annotateCopyEnded(operation, result)
        }
    }

    /// #1237: a copy's failure never names a file; the reasons about access and the original stay.
    static func annotateCopyFailure(_ error: AnnotatedCopyError) -> AnnotatedCopyError {
        switch error {
        case .encodeFailed, .nameExhausted, .writeFailed: .clipboardRefused
        default: error
        }
    }

    /// The copy's result. Dropped without a trace when it is late: the mode ended (a close, an image change, a save
    /// that left) or was entered again, so the operation is no longer this window's.
    private func annotateCopyEnded(_ operation: AnnotateBusyOperation,
                                   _ result: Result<AnnotatedCopyClipboardPayload, AnnotatedCopyError>) {
        guard annotateViews.busy === operation, session.isAnnotating else { return }
        operation.spinnerTimer?.cancel()
        annotateViews.busy = nil
        switch result {
        case .success(let payload):
            // OQ-2: the clipboard is cleared only right before this write. #1237: a refused write says the copy's
            // own text; the old content is gone by then (the pasteboard takes no data without clearing first).
            let item = NSPasteboardItem()
            item.setData(payload.data, forType: NSPasteboard.PasteboardType(payload.type.identifier))
            guard annotateClipboardWrite(annotatePasteboard, [item]) else { return annotateCopyFailed(.clipboardRefused) }
            syncAnnotateUI()
            showAnnotateResultHUD(.copied)
        case .failure(let error):
            annotateCopyFailed(Self.annotateCopyFailure(error))
        }
    }

    /// The old HUD goes and the button is restored before the existing alert; never ✓. fix1 F1: under an open leave
    /// prompt the alert waits for the answer (`showHeldAnnotateCopyFailure` after 取消; 存储/不存储 drop it).
    private func annotateCopyFailed(_ error: AnnotatedCopyError) {
        removeAnnotateResultHUD()
        annotateViews.heldCopyFailure = error
        syncAnnotateUI()
    }

    /// A leave prompt (Annotate's or the shared departure alert) is waiting for its answer.
    var annotateLeavePromptOpen: Bool { session.annotateMode?.prompt != nil || departureAlertShown }

    /// fix1 F1: shows a copy failure held back while a prompt was open, once none is (a plain ⌘S save does not hold
    /// it: during a save the behaviour stays as before).
    func showHeldAnnotateCopyFailure() {
        guard let error = annotateViews.heldCopyFailure, session.isAnnotating, !annotateLeavePromptOpen else { return }
        annotateViews.heldCopyFailure = nil
        annotateUI.showCopyFailure(error, window: window)
    }

    /// fix1 F1/M2: ends the running copy at once: operation, spinner and render task, and any alert it held back.
    /// Nothing it returns later has an effect. 存储/不存储 in a leave prompt and leaving the mode call it; the caller
    /// syncs the strip.
    func endAnnotateCopy() {
        annotateViews.heldCopyFailure = nil
        guard let operation = annotateViews.busy, operation.action == .copy else { return }
        operation.spinnerTimer?.cancel()
        operation.task?.cancel()
        annotateViews.busy = nil
    }

    /// Replaces any HUD with a new one for its kind's lifetime, counted from now (the successful result). The first
    /// HUD's timer cannot remove the second.
    func showAnnotateResultHUD(_ kind: AnnotateResultHUD.Kind) {
        guard let content = window?.contentView else { return }
        removeAnnotateResultHUD()
        let hud = AnnotateResultHUD(kind: kind)
        hud.announce = { [weak self] message in self?.annotateAnnounce(message, self?.window) }
        // Above the overlay and the strip (z-index 9); it takes no clicks and no focus.
        content.addSubview(hud)
        annotateViews.resultHUD = hud
        hud.present(animated: true)
        annotateViews.resultHUDTimer = annotateFeedbackClock.after(kind.lifetime) { [weak self, weak hud] in
            guard let self, let hud, self.annotateViews.resultHUD === hud else { return }
            self.fadeOutResultHUD(hud)
        }
    }

    /// The lifetime ended: the HUD fades out (0.15 s). Still reachable while it fades, so nothing can show beside it
    /// (fix1 M1); its button gives the focus back to the canvas first (#1222).
    private func fadeOutResultHUD(_ hud: AnnotateResultHUD) {
        hud.onHoldChange = nil
        refocusCanvasFromResultHUD()
        endAnnotateSavedLife()
        annotateViews.resultHUD = nil
        annotateViews.resultHUDTimer = nil
        annotateViews.fadingResultHUD = hud
        hud.dismiss(animated: true)
    }

    /// Removes the HUD at once (a failure, a replacement, a document change, leaving the mode, a released hold after
    /// 3 s), and one still fading out. The fade's own end only removes its own view, so it cannot touch a newer HUD.
    /// #1222: a focused button gives the focus back to the canvas first; the save HUD's watches end with it.
    func removeAnnotateResultHUD() {
        annotateViews.resultHUD?.onHoldChange = nil
        annotateViews.fadingResultHUD?.onHoldChange = nil
        refocusCanvasFromResultHUD()
        endAnnotateSavedLife()
        annotateViews.resultHUDTimer?.cancel()
        annotateViews.resultHUDTimer = nil
        annotateViews.resultHUD?.dismiss(animated: false)
        annotateViews.resultHUD = nil
        annotateViews.fadingResultHUD?.dismiss(animated: false)
        annotateViews.fadingResultHUD = nil
    }

    /// Leaving the mode ends the busy state and the HUD with it; their timers never fire.
    func endAnnotateFeedback() {
        endAnnotateCopy()
        removeAnnotateResultHUD()
    }

    // MARK: #1222 the save's busy state

    /// 存储, ⌘S, File › the annotated save and a leave prompt's 存储: busy from the click (the copy's drops); the spinner
    /// in 存储 past 0.3 s.
    func beginAnnotateSave() -> AnnotateBusyOperation {
        let operation = AnnotateBusyOperation(action: .save)
        annotateViews.busy = operation
        startAnnotateSpinner(operation)
        return operation
    }

    /// The save ended: 存储 is itself again (a save from an earlier session finds another operation and leaves it).
    func endAnnotateSave(_ operation: AnnotateBusyOperation) {
        guard annotateViews.busy === operation else { return }
        operation.spinnerTimer?.cancel()
        annotateViews.busy = nil
    }

    /// The spinner shows once 0.3 s have passed, unless the operation ended or was replaced.
    private func startAnnotateSpinner(_ operation: AnnotateBusyOperation) {
        operation.spinnerTimer?.cancel()
        operation.spinnerTimer = annotateFeedbackClock.after(Self.annotateBusyDelay) { [weak self, weak operation] in
            guard let self, let operation, self.annotateViews.busy === operation else { return }
            operation.showsSpinner = true
            self.syncAnnotateUI()
        }
    }

    /// OQ-1: no spinner while a system panel (re-grant, save panel) waits on the user; the 0.3 s count again from the
    /// answer. The actions stay dropped throughout.
    func annotateAwaitingPanel<T>(_ body: () async -> T) async -> T {
        let operation = annotateViews.busy.flatMap { $0.action == .save ? $0 : nil }
        if let operation {
            operation.spinnerTimer?.cancel()
            operation.spinnerTimer = nil
            if operation.showsSpinner {
                operation.showsSpinner = false
                syncAnnotateUI()
            }
        }
        let value = await body()
        if let operation, annotateViews.busy === operation { startAnnotateSpinner(operation) }
        return value
    }

    // MARK: #1222 the save's Result HUD

    /// A written Annotated Copy: the HUD in Annotate Mode (also after a leave the Session refused); on the viewer after a
    /// save that left by Esc or 完成; held back for the next image after one that left for another image (OQ-4); none
    /// for a close or a quit. Its 3 s count from the write.
    func showAnnotateSavedResult(_ url: URL, left reason: AnnotateLeaveReason?, generation: UUID,
                                 request: AccessOperation? = nil) {
        let placement: AnnotateResultHUD.Placement
        var awaiting: UUID?
        if session.isAnnotating {
            placement = .annotate
        } else {
            switch reason {
            case .escape?: placement = .viewer
            case .changeImage?:
                placement = .viewer
                awaiting = generation
            default: return
            }
        }
        removeAnnotateResultHUD()
        let life = AnnotateSavedHUDLife(url: url, placement: placement)
        life.awaitingImage = awaiting
        if awaiting != nil {
            life.request = request
            life.setAtLeave = session.filePreviewSet
        }
        annotateViews.savedLife = life
        annotateViews.resultHUDTimer = annotateFeedbackClock.after(AnnotateResultHUD.Kind.saved.lifetime) {
            [weak self, weak life] in
            guard let self, let life, self.annotateViews.savedLife === life else { return }
            life.expired = true
            // Never shown (the next image did not come in time): dropped without a trace.
            guard let hud = self.annotateViews.resultHUD else { return self.endAnnotateSavedLife() }
            // OQ-2: a held HUD waits for the release.
            if !hud.isHeld { self.fadeOutResultHUD(hud) }
        }
        if awaiting == nil { presentAnnotateSavedHUD(life) } else { watchAnnotateSavedImage(life) }
    }

    private func presentAnnotateSavedHUD(_ life: AnnotateSavedHUDLife) {
        guard let content = window?.contentView else { return endAnnotateSavedLife() }
        // S24: the viewer shows one result at a time.
        if life.placement == .viewer { dismissViewerSavedConfirmation() }
        let hud = AnnotateResultHUD(kind: .saved, title: String(localized: "Saved as"),
                                    fileName: life.url.lastPathComponent, finderTitle: String(localized: "Show in Finder"))
        hud.placement = life.placement
        hud.announce = { [weak self] message in self?.annotateAnnounce(message, self?.window) }
        let url = life.url
        hud.onReveal = { [weak self] in self?.annotateRevealInFinder(url) }
        // OQ-2: released after the 3 s, it goes at once; released before, the timer removes it at the 3 s mark.
        hud.onHoldChange = { [weak self, weak hud, weak life] held in
            guard let self, let hud, let life, !held, life.expired, self.annotateViews.resultHUD === hud else { return }
            self.removeAnnotateResultHUD()
        }
        life.revision = session.annotateMode?.document.revision
        // r1b (M1): on the viewer it centres in the image area, the canvas beside the sidebar and the Inspector.
        if life.placement == .viewer { hud.imageArea = viewerImageArea(in: content) }
        // Above the overlay and the strip; showing it never moves the focus.
        content.addSubview(hud)
        annotateViews.resultHUD = hud
        hud.present(animated: true)
        if life.placement == .viewer { watchViewerSavedHUD(life) }
    }

    /// Any change to the document removes an Annotate Mode save HUD at once, held or not; selection and tools keep it.
    func removeStaleAnnotateSavedHUD(revision: Int) {
        guard let life = annotateViews.savedLife, life.placement == .annotate, let reported = life.revision,
              reported != revision else { return }
        removeAnnotateResultHUD()
    }

    /// OQ-4, fix1 F1: shows the held-back HUD once the request's own image is there; drops it for good when that
    /// request is superseded, its load fails or is replaced, or the window leaves the viewer (the Grid, ⌘E).
    private func watchAnnotateSavedImage(_ life: AnnotateSavedHUDLife) {
        switch annotateHeldBackState(life) {
        case .show: return presentAnnotateSavedHUD(life)
        case .drop: return removeAnnotateResultHUD()
        case .wait: break
        }
        withObservationTracking {
            _ = session.imageLoader.generation
            _ = session.imageLoader.fileURL
            _ = session.imageStatus
            _ = session.mode
            _ = session.annotateMode
        } onChange: { [weak self, weak life] in
            Task { @MainActor [weak self, weak life] in
                guard let self, let life, !life.ended, self.annotateViews.savedLife === life,
                      self.annotateViews.resultHUD == nil else { return }
                self.watchAnnotateSavedImage(life)
            }
        }
    }

    private enum AnnotateHeldBackState { case wait, show, drop }

    private func annotateHeldBackState(_ life: AnnotateSavedHUDLife) -> AnnotateHeldBackState {
        guard let left = life.awaitingImage else { return .show }
        guard session.mode == .viewing, session.annotateMode == nil else { return .drop }
        let generation = session.imageLoader.generation
        // fix1b: until the request's own open claims its load, nothing loaded means wait (its probe is out, or it ends
        // without an image and the 3 s drop it), and anything that loaded came from elsewhere: browsing, another open.
        guard let claimed = life.claimed else { return generation == left ? .wait : .drop }
        guard life.request?.isCurrent != false, generation == claimed else { return .drop }
        switch session.imageStatus {
        case .showing: return session.imageLoader.fileURL != nil ? .show : .wait
        case .loading, .readingFolder, .detailLimited: return .wait
        default: return .drop
        }
    }

    /// fix1b: an input open starts its image's load here (synchronously, through `open`). A held-back HUD claims that
    /// load only for the request's own open: the request still current, nothing else loaded since the leave, and not
    /// a step in the File Preview Set shown then (the same set by its id; a new request's set, even with the same
    /// files, is another one: fix2). Any other input load first drops the HUD.
    func annotateInputImageOpens(_ open: () -> Void) {
        guard let life = annotateViews.savedLife, let left = life.awaitingImage, life.claimed == nil else { return open() }
        let stepped = session.filePreviewSet.map { set in
            set.id == life.setAtLeave?.id && set.index != life.setAtLeave?.index
        } ?? false
        let own = life.request?.isCurrent != false && session.imageLoader.generation == left && !stepped
        open()
        if own, session.imageLoader.generation != left { life.claimed = session.imageLoader.generation }
        else { removeAnnotateResultHUD() }
    }

    /// S22, S23: the viewer HUD goes with its image (another file or load), the Grid, Annotate Mode and the window.
    private func watchViewerSavedHUD(_ life: AnnotateSavedHUDLife) {
        let file = session.imageLoader.fileURL, generation = session.imageLoader.generation
        observeViewerSavedHUD(life) { [weak self] in
            guard let self else { return true }
            return self.session.imageLoader.fileURL != file || self.session.imageLoader.generation != generation
                || self.session.imageStatus != .showing || self.session.mode != .viewing || self.session.annotateMode != nil
        }
        // r1b (M1): the sidebar, the Inspector or a resize moves the canvas; the HUD follows it.
        canvas.postsFrameChangedNotifications = true
        life.observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                                     object: canvas, queue: nil) { [weak self, weak life] _ in
            MainActor.assumeIsolated {
                guard let self, let life, self.annotateViews.savedLife === life, let hud = self.annotateViews.resultHUD,
                      let content = hud.superview else { return }
                hud.imageArea = self.viewerImageArea(in: content)
            }
        })
        guard let window else { return }
        life.observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                     object: window, queue: nil) { [weak self, weak life] _ in
            MainActor.assumeIsolated {
                guard let self, let life, self.annotateViews.savedLife === life else { return }
                self.removeAnnotateResultHUD()
            }
        })
    }

    private func observeViewerSavedHUD(_ life: AnnotateSavedHUDLife, stale: @escaping @MainActor () -> Bool) {
        withObservationTracking {
            _ = session.imageLoader.fileURL
            _ = session.imageLoader.generation
            _ = session.imageStatus
            _ = session.mode
            _ = session.annotateMode
        } onChange: { [weak self, weak life] in
            Task { @MainActor [weak self, weak life] in
                guard let self, let life, !life.ended, self.annotateViews.savedLife === life else { return }
                if stale() { self.removeAnnotateResultHUD() } else { self.observeViewerSavedHUD(life, stale: stale) }
            }
        }
    }

    /// The area the viewer shows the image in: the canvas, in `content`'s coordinates.
    private func viewerImageArea(in content: NSView) -> CGRect {
        content.convert(canvas.frame, from: canvas.superview)
    }

    private func endAnnotateSavedLife() {
        annotateViews.savedLife?.end()
        annotateViews.savedLife = nil
    }

    /// The HUD's button gives the focus back to the canvas, never to the window or nil.
    func refocusCanvasFromResultHUD() {
        guard let window, let responder = window.firstResponder as? NSView else { return }
        let huds = [annotateViews.resultHUD, annotateViews.fadingResultHUD].compactMap { $0 }
        guard huds.contains(where: { responder.isDescendant(of: $0) }) else { return }
        session.updateFocus(.canvas)
        applyFocus(.canvas)
    }

    /// S12: Tab from the canvas reaches the save HUD's button; Tab or Shift-Tab from it returns to the canvas; Space and
    /// Return press it; Esc returns to the canvas and then acts as it would there. nil leaves the key to the window.
    func consumeAnnotateResultHUDKey(_ event: NSEvent) -> Bool? {
        guard event.type == .keyDown, let hud = annotateViews.resultHUD, hud.kind == .saved,
              let button = hud.finderButton, let window, window.attachedSheet == nil, !departureAlertShown,
              !menuTracking(), event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let onButton = window.firstResponder === button
        switch event.keyCode {
        case 48:
            if onButton {
                refocusCanvasFromResultHUD()
                return true
            }
            guard window.firstResponder === canvas, !event.modifierFlags.contains(.shift) else { return nil }
            return window.makeFirstResponder(button) ? true : nil
        case 49, 36, 76:
            guard onButton else { return nil }
            button.performClick(nil)
            return true
        case 53:
            if onButton { refocusCanvasFromResultHUD() }
            return nil
        default:
            return nil
        }
    }

    /// The strip's busy look: the action, once past 0.3 s.
    var annotateStripBusy: AnnotateBusyAction? {
        guard let busy = annotateViews.busy, busy.showsSpinner else { return nil }
        return busy.action
    }
}
