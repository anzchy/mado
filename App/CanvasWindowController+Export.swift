import AppKit
import ObjectiveC
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI
import Observation

@MainActor private final class ViewerExportHostState: NSObject {
    var admitting = false
    var flow: ViewerExportFlow?
    var flowOverride: ViewerExportFlow?
    var feedback: ((ViewerExportFlow.Result) -> Void)?
    var savedConfirmation: AnnotateSaveConfirmationView?
    var confirmationSource: URL?
    var confirmationGeneration: UUID?
    var confirmationID = UUID()
    var closeObserver: NSObjectProtocol?
    var resizeObserver: NSObjectProtocol?
}

@MainActor private var viewerExportHostKey: UInt8 = 0

extension CanvasWindowController {
    private var exportHost: ViewerExportHostState {
        if let state = objc_getAssociatedObject(self, &viewerExportHostKey) as? ViewerExportHostState { return state }
        let state = ViewerExportHostState()
        objc_setAssociatedObject(self, &viewerExportHostKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    var exportFeedback: ((ViewerExportFlow.Result) -> Void)? {
        get { exportHost.feedback }
        set { exportHost.feedback = newValue }
    }

    /// Native host tests supply a controlled destination while keeping the real command and completion path.
    var exportFlowOverride: ViewerExportFlow? {
        get { exportHost.flowOverride }
        set { exportHost.flowOverride = newValue }
    }

    var activeExportSheet: ExportOptionsSheet? { exportHost.flow?.activeSheet }

    /// Viewer Export and Save Copy share the approved saved confirmation without Annotate's mark state.
    func showViewerSavedConfirmation(_ url: URL) {
        guard let window, window.isVisible, let content = window.contentView,
              session.mode == .viewing, session.annotateMode == nil,
              session.imageStatus == .showing, let source = session.imageLoader.fileURL,
              session.imageLoader.presented != nil else { return }
        dismissViewerSavedConfirmation()
        let state = exportHost
        let view = AnnotateSaveConfirmationView(fileName: url.lastPathComponent)
        // The shared component sizes its single-line label to its intrinsic width. Give the Viewer copy a small
        // metric-drift margin while keeping the same controls, gaps and docking position.
        let labelHeadroom = ceil(view.messageField.frame.width * 0.01)
        view.messageField.frame.size.width += labelHeadroom
        view.revealButton.frame.origin.x += labelHeadroom
        view.closeButton.frame.origin.x += labelHeadroom
        view.frame.size.width += labelHeadroom
        view.messageField.lineBreakMode = .byTruncatingMiddle
        view.messageField.cell?.truncatesLastVisibleLine = true
        view.messageField.toolTip = view.messageField.stringValue
        view.messageField.setAccessibilityLabel(view.messageField.stringValue)
        view.onReveal = { [weak self] in self?.annotateRevealInFinder(url) }
        view.onClose = { [weak self] in
            self?.dismissViewerSavedConfirmation()
            if let self { self.window?.makeFirstResponder(self.canvas) }
        }
        content.addSubview(view)
        state.savedConfirmation = view
        fitViewerSavedConfirmation(view, in: content)
        state.resizeObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: content, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let view = self.exportHost.savedConfirmation,
                          let content = self.window?.contentView else { return }
                    self.fitViewerSavedConfirmation(view, in: content)
                }
            }
        state.confirmationSource = source
        state.confirmationGeneration = session.imageLoader.generation
        let id = state.confirmationID
        state.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissViewerSavedConfirmation() }
            }
        observeViewerSavedConfirmation(id)
    }

    func dismissViewerSavedConfirmation() {
        let state = exportHost
        state.savedConfirmation?.removeFromSuperview()
        state.savedConfirmation = nil
        state.confirmationSource = nil
        state.confirmationGeneration = nil
        state.confirmationID = UUID()
        if let observer = state.closeObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = state.resizeObserver { NotificationCenter.default.removeObserver(observer) }
        state.closeObserver = nil
        state.resizeObserver = nil
    }

    private func fitViewerSavedConfirmation(_ view: AnnotateSaveConfirmationView, in content: NSView) {
        // The approved dock is centred over the image area (content width minus the 64-point strip).
        // Keep its existing control sizes, gaps and padding; only the message can yield space.
        let fixedWidth = view.frame.width - view.messageField.frame.width
        let naturalWidth = ceil(view.messageField.intrinsicContentSize.width)
        let headroom = ceil(naturalWidth * 0.01)
        let availableWidth = max(0, content.bounds.width - 64)
        let messageWidth = min(naturalWidth + headroom, max(0, availableWidth - fixedWidth))
        let delta = messageWidth - view.messageField.frame.width
        view.messageField.frame.size.width = messageWidth
        view.revealButton.frame.origin.x += delta
        view.closeButton.frame.origin.x += delta
        view.frame.size.width += delta
        view.resize(withOldSuperviewSize: .zero)
    }

    private func observeViewerSavedConfirmation(_ id: UUID) {
        let state = exportHost
        guard state.confirmationID == id, state.savedConfirmation != nil else { return }
        let current = session.imageLoader.fileURL == state.confirmationSource
            && session.imageLoader.generation == state.confirmationGeneration
            && session.imageStatus == .showing && session.mode == .viewing
            && session.annotateMode == nil && window?.isVisible == true
        guard current else { dismissViewerSavedConfirmation(); return }
        withObservationTracking {
            _ = session.imageLoader.fileURL
            _ = session.imageLoader.generation
            _ = session.imageStatus
            _ = session.mode
            _ = session.annotateMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeViewerSavedConfirmation(id) }
        }
    }

    var canExportFromMenu: Bool {
        guard !exportHost.admitting, exportHost.flow?.isBusy != true, window?.attachedSheet == nil else { return false }
        return session.mode == .viewing && !gridShellVisible && !session.isAnnotating
            && session.imageStatus == .showing && session.imageLoader.presented != nil
            && session.imageLoader.fileURL != nil && canvas.hasImage
            && EditRecipe.isEditable(formatIdentifier: canvas.formatIdentifier)
    }

    /// Capture the displayed image and recipe before resolving its existing access grant.
    func requestExport() {
        guard canExportFromMenu, let source = session.imageLoader.fileURL, let window else { return }
        let generation = session.imageLoader.generation
        let recipe = session.editRecipe
        let state = exportHost
        state.admitting = true
        let current: @MainActor () -> Bool = { [weak self, weak window] in
            guard let self, let window else { return false }
            return self.window === window && window.isVisible
                && self.session.mode == .viewing && !self.gridShellVisible && !self.session.isAnnotating
                && self.session.imageStatus == .showing && self.session.imageLoader.presented != nil
                && self.session.imageLoader.fileURL == source
                && self.session.imageLoader.generation == generation
                && self.session.editRecipe == recipe
        }
        Task { [weak self, weak window] in
            guard let self, let window else { state.admitting = false; return }
            do {
                let services = try await self.accessServices.value
                let root = await services.files.rootCovering(source)
                guard current(), window.attachedSheet == nil else { state.admitting = false; return }
                let access: AccessRequest = root.map { .root($0, file: source) } ?? .fileGrant(source)
                let flow = state.flow ?? state.flowOverride ?? ViewerExportFlow(window: window, leases: services.files)
                state.flow = flow
                let admitted = flow.start(source: source, recipe: recipe, access: access,
                                          isCurrent: current) { [weak self] result in
                    guard let self else { return }
                    if case .cancelled = result { return }
                    if case .noLongerCurrent = result { return }
                    if let feedback = self.exportHost.feedback { feedback(result); return }
                    switch result {
                    case .saved(let url): self.annotateUI.showSaved(url, window: self.window)
                    case .failed:
                        guard let window = self.window, window.isVisible else { return }
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = String(localized: "The file couldn't be written.")
                        alert.beginSheetModal(for: window) { _ in }
                    case .cancelled, .noLongerCurrent: break
                    }
                }
                state.admitting = false
                if !admitted { return }
            } catch {
                state.admitting = false
                guard current() else { return }
                if let feedback = state.feedback { feedback(.failed(.accessLost)) }
                else {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = String(localized: "The file couldn't be written.")
                    alert.beginSheetModal(for: window) { _ in }
                }
            }
        }
    }
}
