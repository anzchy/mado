import AppKit
import ImageIO
import os
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

enum FolderRegrantPurpose {
    case annotatedCopy, editedCopy

    struct Presentation {
        let title: String
        let prompt: String
        let message: String
    }

    func presentation(folder: URL, localize: (String) -> String) -> Presentation {
        let title = localize("Grant Folder Access")
        let prompt = localize("Grant Folder")
        let message: String
        switch self {
        case .annotatedCopy:
            message = String(format: localize("To save the annotated copy in “%@”, grant access to this folder again."),
                             folder.lastPathComponent)
        case .editedCopy:
            message = localize("Mado isn't allowed to write in this folder.")
        }
        return Presentation(title: title, prompt: prompt, message: message)
    }
}

/// The native surfaces Annotate Mode asks through; tests replace them.
@MainActor protocol AnnotateNativeUI: AnyObject {
    /// 保存副本/不保存/取消 for unsaved edits (#1065: the one departure alert).
    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?,
                    answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void)
    /// A save panel prefilled with the original's folder and the planned name; nil when cancelled.
    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL?
    func showSaved(_ url: URL, window: NSWindow?)
    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?)
    /// ADR-006: the system open panel on a root whose stored bookmark refused a write; nil when cancelled.
    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL?
}

/// What to do once a leave that asked 存储/不存储/取消 has been answered (and any save has finished).
struct AnnotatePendingLeave {
    let proceed: @MainActor () -> Void
    let refused: @MainActor () -> Void
}

/// Lets close and quit tell an answer given at once from one that arrives after a prompt or a save.
@MainActor final class AnnotateSyncAnswer {
    var waiting = true
    var value: Bool?
}

/// The native surfaces: a standard NSSavePanel and failure alert. Page 39's sheet and confirmation
/// (`InWindowAnnotateUI`) fall back to the alert and the announcement when the window has no content.
@MainActor final class AlertAnnotateUI: AnnotateNativeUI {
    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?,
                    answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save the annotated copy before leaving?")
        alert.informativeText = String(localized: "Your marks will be lost if you don't save them.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Don't Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { answer(Self.choice(response)) }
            }
        } else {
            answer(Self.choice(alert.runModal()))
        }
    }

    nonisolated static func choice(_ response: NSApplication.ModalResponse) -> AnnotateLeaveChoice {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertSecondButtonReturn: .discard
        default: .cancel
        }
    }

    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.directoryURL = folder
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    /// ADR-006: the system open panel on the folder, as for any grant; choosing it again replaces the stored bookmark.
    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL? {
        let panel = NSOpenPanel()
        let presentation = purpose.presentation(folder: folder) { String(localized: String.LocalizationValue($0)) }
        panel.title = presentation.title
        panel.prompt = presentation.prompt
        panel.message = presentation.message
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    /// The VoiceOver announcement; `InWindowAnnotateUI` adds page 39's confirmation.
    func showSaved(_ url: URL, window: NSWindow?) {
        let message = String(format: String(localized: "Saved as %@"), url.lastPathComponent)
        NSAccessibility.post(element: window ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The annotated copy wasn't saved.")
        alert.informativeText = Self.reason(error)
        if let window, window.isVisible { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    static func reason(_ error: AnnotatedCopyError) -> String {
        switch error {
        case .permissionDenied: String(localized: "Mado isn't allowed to write in this folder.")
        case .diskFull: String(localized: "There isn't enough space on the disk.")
        case .folderMissing: String(localized: "The folder is no longer available.")
        case .sourceMissing: String(localized: "The original image is no longer available.")
        case .sourceIsTarget: String(localized: "The annotated copy can't replace the original image.")
        case .accessLost: String(localized: "Mado no longer has access to this folder.")
        case .encodeFailed, .nameExhausted, .writeFailed: String(localized: "The file couldn't be written.")
        }
    }
}

/// i694-fix1: the #694 intent-drop notice, in the lifecycle category with the hand-off outcome.
private let annotateLifecycleLogger = Logger(subsystem: "io.github.anzchy.mado", category: "lifecycle")

/// #690 (P7-11): Annotate Mode in the viewer window. The Session owns the state; this wires keys, menus, the
/// unsaved-marks prompt, close and quit, and performs the save (decode, flatten, plan, write or save panel).
extension CanvasWindowController {
    var canEnterAnnotateFromMenu: Bool {
        let responder = window?.firstResponder
        let fromOCREditor = recogniseTextAdapter.panelEditor.map { responder === $0 } ?? false
        let isOtherTextInput = responder is NSTextInputClient && !fromOCREditor
        guard !session.isAnnotating, !isOtherTextInput, window?.attachedSheet == nil else { return false }
        guard fromOCREditor else { return session.canEnterAnnotateMode }
        // #687 fix r5 (F5): a composition belongs to the input method; entry would drop it.
        if recogniseTextAdapter.isComposing { return false }
        // #687 fix r5: the Session records the OCR editor as typing (with the Inspector shown). Entry closes OCR and
        // moves focus to the canvas before the Session checks again, so admission is judged from the canvas.
        return AnnotateModeState.canEnter(mode: session.mode, hasImage: hasImage, status: session.imageStatus, focus: .canvas)
    }
    var canSaveAnnotatedCopyFromMenu: Bool {
        (session.canSaveAnnotatedCopy || annotatePendingText) && window?.attachedSheet == nil && !annotateSheetShown
    }

    /// #692: text being typed that ⌘S would commit first, so the first text mark can be saved straight away.
    var annotatePendingText: Bool {
        guard let overlay = annotateViews.overlay, overlay.isEditingText, session.annotateMode?.isSaving == false,
              let text = overlay.textEditor?.stringValue else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// #692 fix r1: the field editor holds an input method's marked text.
    private var annotateComposing: Bool { (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true }

    /// #692 fix r1: a move or resize is held on the overlay.
    var annotateDragging: Bool { annotateViews.overlay?.isDragging == true }

    /// #692: ends text editing before anything that acts on the marks (save, a strip action, leaving).
    func commitAnnotateText() {
        annotateViews.overlay?.commitText()
    }

    /// ⌘E.
    func enterAnnotateMode() {
        guard canEnterAnnotateFromMenu else { return }
        recogniseTextAdapter.leaveForAnnotate()
        session.enterAnnotateMode()
        syncAnnotateUI()
    }

    /// ⌘S: stays in Annotate Mode.
    func saveAnnotatedCopy() {
        guard canSaveAnnotatedCopyFromMenu else { return }
        commitAnnotateText()
        guard session.canSaveAnnotatedCopy else { syncAnnotateUI(); return }
        session.saveAnnotatedCopy()
        syncAnnotateUI()
    }

    /// Opening another image, a folder or a recent folder first leaves Annotate Mode; with unsaved marks the
    /// answer decides, and `retry` runs the original request once the mode has ended. #694: every such request ends
    /// an annotate-on-show intent; an open that wants one sets it again (also on `retry`).
    func annotateAllowsImageChange(retry: @escaping @MainActor () -> Void) -> Bool {
        session.dropAnnotateOnShow()
        guard session.isAnnotating else { return true }
        leaveAnnotateMode(.changeImage, proceed: retry)
        return false
    }

    /// #694: a Capture opened by the thumbnail's 标注 enters Annotate Mode once it shows. Watches the loaded file and
    /// its status until the intent is used up or dropped; each intent has its own watch.
    func requestAnnotateOnShow(_ url: URL) {
        session.onAnnotateOnShowDrop = { reason in
            annotateLifecycleLogger.notice("capture annotate intent dropped reason=\(reason.rawValue, privacy: .public)")
        }
        session.requestAnnotateOnShow(url)
        guard let id = session.annotateOnShow?.id else { return }
        observeAnnotateOnShow(id)
    }

    private func observeAnnotateOnShow(_ id: UUID) {
        withObservationTracking {
            _ = session.imageLoader.fileURL
            _ = session.imageStatus
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.session.annotateOnShow?.id == id else {
                    if self.annotateViews.admissionWatch?.id == id { self.endAnnotateAdmissionWatch() }
                    return
                }
                self.applyAnnotateOnShow()
                if self.session.annotateOnShow?.id == id { self.observeAnnotateOnShow(id) }
            }
        }
    }

    /// Enters through ⌘E's path, with its admission (no sheet, no other text field). i694-fix1: shown but refused, the
    /// intent waits for admission; a watch re-judges it until it enters or ends.
    func applyAnnotateOnShow() {
        guard session.annotateOnShow != nil else { return endAnnotateAdmissionWatch() }
        if session.annotateOnShowDecision(canEnter: canEnterAnnotateFromMenu) == .enter { enterAnnotateMode() }
        if let intent = session.annotateOnShow, intent.refused { watchAnnotateAdmission(intent.id) }
        else { endAnnotateAdmissionWatch() }
    }

    private func watchAnnotateAdmission(_ id: UUID) {
        guard annotateViews.admissionWatch?.id != id, let window else { return }
        endAnnotateAdmissionWatch()
        let watch = AnnotateAdmissionWatch(id: id)
        // Judged on the next turn: a sheet is still attached while its end is being posted.
        let recheck: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.annotateViews.admissionWatch === watch else { return }
                guard self.session.annotateOnShow?.id == id else { return self.endAnnotateAdmissionWatch() }
                if self.canEnterAnnotateFromMenu { self.applyAnnotateOnShow() }
            }
        }
        watch.observers = [NSWindow.didEndSheetNotification, NSWindow.didUpdateNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { _ in recheck() }
        }
        watch.responder = window.observe(\.firstResponder, options: [.new]) { _, _ in recheck() }
        annotateViews.admissionWatch = watch
    }

    private func endAnnotateAdmissionWatch() {
        annotateViews.admissionWatch?.end()
        annotateViews.admissionWatch = nil
    }

    /// The input was admitted or refused. If its file never reached the loader (unsupported, a notice, an access
    /// failure), the intent ends; otherwise it is judged now, for a file that was already showing.
    func annotateOnShowInputEnded() {
        guard let intent = session.annotateOnShow else { return }
        guard session.imageLoader.fileURL.map(CaptureAnnotateHandoff.resolvedPath) == intent.path else {
            session.dropAnnotateOnShow(.notLoaded)
            return
        }
        applyAnnotateOnShow()
    }

    /// Keys inside Annotate Mode: the tool letters V A R T H P N, ⌫/⌦, Esc, ⌘Z/⇧⌘Z, and ←/→/↑/↓ nudging the
    /// selected mark (never changing images). While page 39's sheet is up it takes every key; while text is typed
    /// every plain key goes to the text and Esc only ends the typing; Esc during a drag only cancels it (#692).
    /// nil leaves the key to browsing.
    func consumeAnnotateKey(_ event: NSEvent) -> Bool? {
        guard session.isAnnotating, window?.attachedSheet == nil, !menuTracking() else { return nil }
        if consumeAnnotateSheetKey(event) { return true }
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if let overlay = annotateViews.overlay, overlay.isEditingText {
            guard plain else { return nil }
            // #692 fix r1: while an input method composes, Esc is the input method's (it cancels the composition).
            guard event.keyCode == 53, !annotateComposing else { return false }
            commitAnnotateText()
            syncAnnotateUI()
            return true
        }
        if event.keyCode == 53, plain, annotateViews.overlay?.cancelDrag() == true {
            syncAnnotateUI()
            return true
        }
        let key: AnnotateKey = switch event.keyCode {
        case 51: .delete
        case 117: .forwardDelete
        case 53: .escape
        case 36, 76: .returnKey
        case 123: .leftArrow
        case 124: .rightArrow
        case 125: .downArrow
        case 126: .upArrow
        default: .character(event.charactersIgnoringModifiers ?? "")
        }
        var modifiers: AnnotateKeyModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let focus = focusContext
        guard let action = AnnotateKeyPolicy.action(key: key, modifiers: modifiers, active: true,
                                                    typing: focus == .textInput) else { return nil }
        // #692 fix r1: a held move or resize writes its mark back by index on mouse-up, so nothing may change the
        // marks under it; these keys are consumed and ignored until the mouse is released.
        if annotateDragging {
            switch action {
            case .undo, .redo, .deleteSelection, .nudge, .applyCrop: return true
            default: break
            }
        }
        switch action {
        case .selectRectangle: session.selectAnnotateTool(.rectangle)
        case .undo: session.undoAnnotation()
        case .redo: session.redoAnnotation()
        case .selectTool: session.selectAnnotateTool(.select)
        case .chooseTool(let tool): session.selectAnnotateTool(tool)
        // #693: Return applies a pending crop; with none it is left to the window.
        case .applyCrop: guard session.applyPendingCrop() else { return nil }
        // ⌫/⌦ stay consumed without a selection too; with the crop tool they clear the crop (#693).
        case .deleteSelection:
            if session.annotateMode?.tool == .crop { session.clearCrop() } else { session.deleteSelectedAnnotation() }
        // ←/→/↑/↓ stay consumed even without a selection, so they never change images.
        case .nudge(let dx, let dy): nudgeAnnotation(dx: dx, dy: dy)
        case .requestLeave:
            // Esc first returns focus from a panel or tool to the canvas, as outside Annotate Mode.
            guard focus == .canvas else { return nil }
            // #693: Esc first drops a pending crop.
            if !session.cancelPendingCrop() { leaveAnnotateMode(.escape, proceed: {}) }
        }
        syncAnnotateUI()
        return true
    }

    /// The menu's bare Esc reaches `route` before the window sees the key.
    func routeAnnotateEscape() -> Bool {
        guard session.isAnnotating else { return false }
        if let sheet = annotateViews.sheet {
            sheet.cancelButton.performClick(nil)
            return true
        }
        // #692 fix r1: a composing field keeps the Esc; it is used up here so browsing never sees it.
        if annotateViews.overlay?.isEditingText == true, annotateComposing { return true }
        // #692: Esc first ends the typing, then a drag; only then does it leave.
        if annotateViews.overlay?.isEditingText == true || annotateViews.overlay?.isDragging == true {
            commitAnnotateText()
            annotateViews.overlay?.cancelDrag()
            syncAnnotateUI()
            return true
        }
        guard session.inspectorFocus.focus == .canvas else { return false }
        // #693: Esc first drops a pending crop.
        if session.cancelPendingCrop() {
            syncAnnotateUI()
            return true
        }
        leaveAnnotateMode(.escape, proceed: {})
        return true
    }

    /// ⌘Q and the Dock's Quit: asks while marks are unsaved and replies once answered (and saved).
    func annotateShouldTerminate() -> NSApplication.TerminateReply {
        guard session.isAnnotating else { return .terminateNow }
        let answer = AnnotateSyncAnswer()
        leaveAnnotateMode(.quitApp, proceed: { [weak self] in
            if answer.waiting { answer.value = true } else { self?.annotateTerminateReply(true) }
        }, refused: { [weak self] in
            if answer.waiting { answer.value = false } else { self?.annotateTerminateReply(false) }
        })
        answer.waiting = false
        switch answer.value {
        case true?: return .terminateNow
        case false?: return .terminateCancel
        case nil: return .terminateLater
        }
    }

    /// The close button and ⌘W: asks while marks are unsaved; 存储 closes the window once the copy is written.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        session.dropAnnotateOnShow(.windowClosed)
        guard session.isAnnotating else { return true }
        let answer = AnnotateSyncAnswer()
        leaveAnnotateMode(.closeWindow, proceed: { [weak self] in
            if answer.waiting { answer.value = true } else { self?.window?.close() }
        })
        answer.waiting = false
        return answer.value == true
    }

    /// One leave at a time: a second request while a prompt or a save is pending is refused.
    func leaveAnnotateMode(_ reason: AnnotateLeaveReason, proceed: @escaping @MainActor () -> Void,
                           refused: @escaping @MainActor () -> Void = {}) {
        guard annotatePendingLeave == nil, session.annotateMode?.isSaving != true else { refused(); return }
        commitAnnotateText()
        defer { syncAnnotateUI() }
        switch session.requestLeaveAnnotateMode(reason) {
        case .proceed: proceed()
        case .ask:
            annotatePendingLeave = AnnotatePendingLeave(proceed: proceed, refused: refused)
            annotateUI.askToLeave(EditDeparturePrompt(fileName: session.imageLoader.fileURL?.lastPathComponent ?? "",
                                                      reason: reason), window: window) { [weak self] choice in
                guard let self else { return }
                self.finishAnnotateLeave(self.session.resolveAnnotatePrompt(choice))
            }
        case .saving, .refused: refused()
        }
    }

    private func finishAnnotateLeave(_ outcome: AnnotateLeaveOutcome) {
        defer { syncAnnotateUI() }
        guard outcome != .saving, outcome != .ask, let pending = annotatePendingLeave else { return }
        annotatePendingLeave = nil
        if outcome == .proceed { pending.proceed() } else { pending.refused() }
    }

    /// The image, decoded at full size from the original, with its EXIF orientation.
    private struct AnnotateSource: @unchecked Sendable { let image: CGImage, orientation: Int }

    private func annotateAccess(_ source: URL) async throws(AnnotatedCopyError)
        -> (AccessServices, AccessRequest, AccessRootID?) {
        guard let services = try? await accessServices.value else { throw .accessLost }
        let root = await services.files.rootCovering(source)
        return (services, root.map { .root($0, file: source) } ?? .fileGrant(source), root)
    }

    private nonisolated static func decodeOriginal(_ url: URL) throws(AnnotatedCopyError) -> AnnotateSource {
        guard FileManager.default.fileExists(atPath: url.path) else { throw .sourceMissing }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw .encodeFailed }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return AnnotateSource(image: image, orientation: properties?[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// Reads the original under its lease; a missing file or a lost grant is a typed reason.
    private func annotateFlattened(_ source: URL, marks: [AnnotationMark], crop: CGRect?, services: AccessServices,
                                   access: AccessRequest) async throws(AnnotatedCopyError) -> AnnotateSource {
        let original = try await annotateOriginal(source, services: services, access: access)
        // Full-size flattening runs off the main actor (gpt M3); only the result comes back to the window.
        let flatten = annotateFlatten
        let task = Task.detached(priority: .userInitiated) {
            AnnotateSource(image: try flatten(original.image, original.orientation, marks, crop), orientation: 1)
        }
        do { return try await task.value }
        catch { throw .encodeFailed }
    }

    /// The original, decoded under its lease.
    private func annotateOriginal(_ source: URL, services: AccessServices,
                                  access: AccessRequest) async throws(AnnotatedCopyError) -> AnnotateSource {
        do {
            // A root lease names the root folder; a File Grant lease names the (possibly moved) file itself.
            return try await services.files.withLease(access) { lease in
                try Self.decodeOriginal(lease.rootID == nil ? lease.url : source)
            }
        } catch let error as AnnotatedCopyError { throw error }
        catch FileAccessError.fileDeleted(_) { throw .sourceMissing }
        catch { throw FileManager.default.fileExists(atPath: source.path) ? .accessLost : .sourceMissing }
    }

    /// #693: decodes the original once so the overlay shows each redaction with the copy's own pixels; until then (or
    /// if it cannot be read) a redaction is drawn black.
    func loadAnnotateRedactionSource() {
        guard !annotateViews.redactionSourceRequested, let source = session.annotateMode?.fileURL else { return }
        annotateViews.redactionSourceRequested = true
        let read = annotateRedactionSourceRead ?? { [weak self] url in await self?.readAnnotateRedactionSource(url) }
        // gpt M2: the read belongs to this session's overlay; leaving and re-entering makes a new one, which the old
        // read never reaches. A failed read lets the next sync with a redaction (or the next session) try again.
        let overlay = annotateViews.overlay
        Task { [weak self, weak overlay] in
            let original = await read(source)
            guard let self, let overlay, self.annotateViews.overlay === overlay else { return }
            guard let original else {
                self.annotateViews.redactionSourceRequested = false
                return
            }
            overlay.redactionSource = original
        }
    }

    private func readAnnotateRedactionSource(_ source: URL) async -> AnnotationOverlayView.RedactionSource? {
        guard let granted = try? await annotateAccess(source),
              let original = try? await annotateOriginal(source, services: granted.0, access: granted.1) else { return nil }
        return AnnotationOverlayView.RedactionSource(image: original.image, orientation: original.orientation)
    }

    /// The copy's name: a fresh listing of the folder (inside an Access Root) plus this window's own saves, which a
    /// File Grant cannot list. `preferring` keeps a name shown earlier while it is still free (gpt M1, opus M2).
    func annotatePlannedCopyName(for source: URL, services: AccessServices, root: AccessRootID?,
                                 preferring preferred: AnnotatedCopyName? = nil) async -> AnnotatedCopyName {
        let folder = source.deletingLastPathComponent()
        var existing = annotateViews.savedNames
        if let root {
            existing += (try? await services.files.withLease(.root(root, file: folder)) { _ in
                try FileManager.default.contentsOfDirectory(atPath: folder.path)
            }) ?? []
        }
        return AnnotatedCopyPlan.name(for: source.lastPathComponent, existing: existing,
                                      writableTypes: ImageIOWritableTypes.all, preferring: preferred)
    }

    private func runAnnotatedCopySave(_ request: AnnotateSaveRequest) async -> AnnotateSaveResult {
        guard let source = request.fileURL else { return .failed(.sourceMissing) }
        // The name the unsaved-marks sheet showed, if 存储 answered it.
        let shown = annotateViews.shownName
        annotateViews.shownName = nil
        do throws(AnnotatedCopyError) {
            let (services, access, root) = try await annotateAccess(source)
            let flat = try await annotateFlattened(source, marks: request.marks, crop: request.crop, services: services,
                                                  access: access)
            let folder = source.deletingLastPathComponent()
            let planned = await annotatePlannedCopyName(for: source, services: services, root: root, preferring: shown)
            let writer = AnnotatedCopyWriter(leases: services.files)
            switch request.destination(folder: folder, name: planned.name, access: root == nil ? .fileGrant : .accessRoot) {
            case .direct:
                do throws(AnnotatedCopyError) {
                    return .saved(try await writer.write(flat.image, folder: folder, target: .create(planned),
                                                         source: source, request: access))
                } catch {
                    guard error == .permissionDenied else { throw error }
                }
                // A root stored read-only (before ADR-020) refuses the write: re-grant it once and retry (ADR-006).
                if let root, let regranted = await annotateRegrant(root, source: source, services: services) {
                    do throws(AnnotatedCopyError) {
                        return .saved(try await writer.write(flat.image, folder: folder, target: .create(planned),
                                                             source: source, request: regranted))
                    } catch {
                        guard error == .permissionDenied else { throw error }
                    }
                }
                // Still refused, or not re-granted: the prefilled panel for the same ⌘S (ADR-020).
                return try await annotatePanelSave(flat, planned: planned, folder: folder, source: source,
                                                   access: access, writer: writer, afterRefusal: true)
            case .savePanel:
                return try await annotatePanelSave(flat, planned: planned, folder: folder, source: source,
                                                   access: access, writer: writer, afterRefusal: request.directRefused)
            }
        } catch {
            return .failed(error)
        }
    }

    /// The system open panel on the root folder. Only the same folder (by identity) replaces the stored bookmark, now
    /// writable; another folder becomes a root of its own and the copy goes through the save panel. nil when cancelled
    /// or when the selection cannot be granted.
    private func annotateRegrant(_ root: AccessRootID, source: URL, services: AccessServices) async -> AccessRequest? {
        guard let folder = await services.files.rootURL(root),
              let chosen = await annotateUI.regrantFolder(folder, purpose: .annotatedCopy, window: window),
              let result = try? await services.reselect(root, folder: chosen, reference: nil), result.restored,
              let covering = await services.files.rootCovering(source) else { return nil }
        return .root(covering, file: source)
    }

    private func annotatePanelSave(_ flat: AnnotateSource, planned: AnnotatedCopyName, folder: URL, source: URL,
                                   access: AccessRequest, writer: AnnotatedCopyWriter,
                                   afterRefusal: Bool) async throws(AnnotatedCopyError) -> AnnotateSaveResult {
        guard let chosen = await annotateUI.chooseSaveLocation(folder: folder, name: planned.name, type: planned.type,
                                                               window: window) else {
            // Cancelling the panel that replaced a refused direct write still reports the refusal.
            return afterRefusal ? .failed(.permissionDenied) : .panelCancelled
        }
        return .saved(try await writer.write(flat.image, folder: chosen.deletingLastPathComponent(),
                                             target: .replace(chosen, type: planned.type), source: source, request: access))
    }

    private func annotateSaveEnded(_ result: AnnotateSaveResult) {
        if case .saved(let url) = result { annotateRecordSaved(url) }
        let outcome = session.annotateSaveFinished(result)
        defer { syncAnnotateUI() }
        switch result {
        case .saved(let url): annotateUI.showSaved(url, window: window)
        case .failed(let error): annotateUI.showSaveFailure(error, window: window)
        case .panelCancelled: break
        }
        if let outcome { finishAnnotateLeave(outcome) }
    }

    /// ⌘C: the flattened full image; nothing is written and the marks stay unsaved.
    private func copyAnnotatedImage() {
        // #693: a pending crop is applied first, so the copy is the crop the window shows.
        if session.applyPendingCrop() { syncAnnotateUI() }
        guard let state = session.annotateMode, let source = state.fileURL else { return }
        let marks = state.document.marks, crop = state.document.crop
        let pasteboard = annotatePasteboard
        Task { [weak self] in
            guard let self else { return }
            do throws(AnnotatedCopyError) {
                let (services, access, _) = try await self.annotateAccess(source)
                let flat = try await self.annotateFlattened(source, marks: marks, crop: crop, services: services,
                                                            access: access)
                let image = NSImage(cgImage: flat.image, size: NSSize(width: flat.image.width, height: flat.image.height))
                pasteboard.clearContents()
                pasteboard.writeObjects([image])
            } catch {
                self.annotateUI.showSaveFailure(error, window: self.window)
            }
        }
    }
}

extension CanvasWindowController: AnnotateSaveHost {
    func performAnnotatedCopySave(_ request: AnnotateSaveRequest) {
        annotateSaveTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runAnnotatedCopySave(request)
            self.annotateSaveTask = nil
            self.annotateSaveEnded(result)
        }
    }
}

extension CanvasWindowController: NSMenuItemValidation {
    /// Edit › Undo/Redo/Copy reach the window controller only when no text field claims them.
    /// Page 39's sheet blocks them like a native sheet would. Outside Annotate Mode they step the window's undo
    /// manager, which holds the viewer's rotations (#1048 fix1); in Annotate Mode they step the marks.
    @objc func undo(_ sender: Any?) {
        guard !annotateSheetShown, annotateViews.overlay?.isEditingText != true, !annotateDragging else { return }
        guard session.isAnnotating else { window?.undoManager?.undo(); return }
        session.undoAnnotation()
        syncAnnotateUI()
    }
    @objc func redo(_ sender: Any?) {
        guard !annotateSheetShown, annotateViews.overlay?.isEditingText != true, !annotateDragging else { return }
        guard session.isAnnotating else { window?.undoManager?.redo(); return }
        session.redoAnnotation()
        syncAnnotateUI()
    }
    @objc func copy(_ sender: Any?) {
        guard !annotateSheetShown else { return }
        copyAnnotatedImage()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // While text is typed, Undo and Redo belong to the text, never to the marks (#692); during a held move or
        // resize they are off (#692 fix r1).
        let blocked = annotateSheetShown || annotateViews.overlay?.isEditingText == true || annotateDragging
        let state = blocked ? nil : session.annotateMode
        if !blocked, !session.isAnnotating {
            // #1048 fix1: outside Annotate Mode, Undo/Redo follow the window's undo manager (the rotations).
            switch item.action {
            case #selector(undo(_:)): return window?.undoManager?.canUndo == true
            case #selector(redo(_:)): return window?.undoManager?.canRedo == true
            default: break
            }
        }
        switch item.action {
        case #selector(undo(_:)): return state?.document.canUndo == true
        case #selector(redo(_:)): return state?.document.canRedo == true
        case #selector(copy(_:)): return state?.fileURL != nil
        // Other actions the window controller answers keep their default (enabled).
        default: return true
        }
    }
}
