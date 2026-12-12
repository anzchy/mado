import AppKit
import MadoCore
import MadoApplication
import MadoInfrastructure
import UniformTypeIdentifiers

/// Owns one export per Viewer window, from admission through the final write callback.
/// The host supplies its captured source, recipe, access request and generation check.
@MainActor final class ViewerExportFlow {
    enum Result {
        case saved(URL)
        case cancelled
        case failed(ViewerExportOperationError)
        /// The captured export may have finished, but a different image now owns Viewer feedback.
        case noLongerCurrent
    }
    typealias Destination = @MainActor (URL, ExportFormat, NSWindow) async throws -> ExportSaveSelection?
    typealias Prepare = @MainActor (ViewerExportOperation, URL, EditRecipe, AccessRequest) async throws -> ExportOptionsModel
    typealias Current = @MainActor () -> Bool
    typealias Completion = @MainActor (Result) -> Void

    private final class Invocation {
        enum Phase { case preparing, options, running }
        let id = UUID()
        let operation: ViewerExportOperation
        let access: AccessRequest
        let isCurrent: Current
        let completion: Completion
        var sheet: ExportOptionsSheet?
        var phase: Phase = .preparing
        var closed = false
        init(operation: ViewerExportOperation, access: AccessRequest,
             isCurrent: @escaping Current, completion: @escaping Completion) {
            self.operation = operation
            self.access = access
            self.isCurrent = isCurrent
            self.completion = completion
        }
    }

    private weak var window: NSWindow?
    private let leases: any AccessLeasing
    private let engine: any ExportEngine
    private let writer: ExportWriter?
    private let destination: Destination
    private let prepareModel: Prepare
    private var invocation: Invocation?

    var isBusy: Bool { invocation != nil }
    var activeSheet: ExportOptionsSheet? { invocation?.sheet }

    init(window: NSWindow, leases: any AccessLeasing, engine: any ExportEngine = ExportEncoder(),
         writer: ExportWriter? = nil, destination: Destination? = nil, prepare: Prepare? = nil) {
        self.window = window
        self.leases = leases
        self.engine = engine
        self.writer = writer
        self.destination = destination ?? Self.nativeDestination
        self.prepareModel = prepare ?? { operation, source, recipe, access in
            try await operation.prepare(source: source, recipe: recipe, access: access)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @discardableResult
    func start(source: URL, recipe: EditRecipe, access: AccessRequest,
               isCurrent: @escaping Current, completion: @escaping Completion) -> Bool {
        guard invocation == nil, let window, window.attachedSheet == nil, isCurrent() else { return false }
        let destination = self.destination
        let operation = ViewerExportOperation(leases: leases, engine: engine, writer: writer,
            chooser: { [weak window] source, format in
                guard let window else { throw ViewerExportOperationError.destinationFailed }
                return try await destination(source, format, window)
            })
        let current = Invocation(operation: operation, access: access,
                                 isCurrent: isCurrent, completion: completion)
        invocation = current
        let id = current.id
        Task { [weak self] in
            await self?.prepare(id: id, operation: operation, source: source, recipe: recipe, access: access)
        }
        return true
    }

    private func prepare(id: UUID, operation: ViewerExportOperation, source: URL,
                         recipe: EditRecipe, access: AccessRequest) async {
        do {
            let model = try await prepareModel(operation, source, recipe, access)
            guard let current = invocation, current.id == id else {
                model.close()
                return
            }
            guard !current.closed, current.isCurrent(), let window, window.attachedSheet == nil else {
                model.close()
                finish(id: id, result: .noLongerCurrent)
                return
            }
            let sheet = ExportOptionsSheet(model: model,
                onCancel: { [weak self] in self?.finish(id: id, result: .cancelled) },
                onSubmit: { [weak self] submission in self?.submit(id: id, submission: submission) })
            current.sheet = sheet
            sheet.show(for: window)
            if window.attachedSheet == nil {
                current.sheet = nil
                model.close()
                finish(id: id, result: .failed(.destinationFailed))
            } else {
                current.phase = .options
            }
        } catch let error as ViewerExportOperationError {
            finish(id: id, result: .failed(error))
        } catch {
            finish(id: id, result: .failed(.accessLost))
        }
    }

    private func submit(id: UUID, submission: ExportSubmission) {
        guard let current = invocation, current.id == id else { return }
        current.sheet = nil
        guard !current.closed, current.isCurrent() else {
            finish(id: id, result: .noLongerCurrent)
            return
        }
        current.phase = .running
        guard let window, window.attachedSheet == nil else {
            finish(id: id, result: .failed(.destinationFailed))
            return
        }
        // A submitted export owns its immutable input and must finish even if the
        // Viewer controller is released after its window closes.
        Task { [self] in
            await run(id: id, submission: submission)
        }
    }

    private func run(id: UUID, submission: ExportSubmission) async {
        guard let current = invocation, current.id == id else { return }
        do {
            let output = try await current.operation.run(submission, access: current.access)
            finish(id: id, result: output.map(Result.saved) ?? .cancelled)
        } catch let error as ViewerExportOperationError {
            finish(id: id, result: .failed(error))
        } catch {
            finish(id: id, result: .failed(.accessLost))
        }
    }

    private func finish(id: UUID, result: Result) {
        guard let current = invocation, current.id == id else { return }
        invocation = nil
        current.completion(!current.closed && current.isCurrent() ? result : .noLongerCurrent)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let current = invocation else { return }
        current.closed = true
        switch current.phase {
        case .preparing:
            finish(id: current.id, result: .noLongerCurrent)
        case .options:
            // The window is already closing; ending its sheet reentrantly from
            // willClose can corrupt AppKit's animation cleanup. Retire our
            // model and admission, and let AppKit close the attached sheet.
            current.sheet?.model.close()
            finish(id: current.id, result: .noLongerCurrent)
        case .running:
            // A submitted write keeps its captured source and intent. Only feedback is suppressed.
            break
        }
    }

    private static func nativeDestination(source: URL, format: ExportFormat,
                                          window: NSWindow) async throws -> ExportSaveSelection? {
        let type: UTType = format == .png ? .png : .jpeg
        let proposedName = source.deletingPathExtension().lastPathComponent + "-edited." +
            (type.preferredFilenameExtension ?? (format == .png ? "png" : "jpg"))
        return try await ExportSavePanel().choose(source: source,
            directory: source.deletingLastPathComponent(), proposedName: proposedName,
            type: type, window: window)
    }
}
