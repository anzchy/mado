import AppKit
import ObjectiveC
import MadoApplication
import MadoCore
import MadoInfrastructure

@MainActor private final class ViewerExportHostState: NSObject {
    var admitting = false
    var flow: ViewerExportFlow?
    var flowOverride: ViewerExportFlow?
    var feedback: ((ViewerExportFlow.Result) -> Void)?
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
                let flow = state.flow ?? ViewerExportFlow(window: window, leases: services.files)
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
