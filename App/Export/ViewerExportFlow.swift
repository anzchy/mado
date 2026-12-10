import AppKit
import MadoCore
import MadoApplication
import MadoInfrastructure

/// One Viewer window's export invocation boundary.
@MainActor final class ViewerExportFlow {
    enum Result {
        case saved(URL)
        case cancelled
        case failed(ViewerExportOperationError)
        case noLongerCurrent
    }
    typealias Destination = @MainActor (URL, ExportFormat, NSWindow) async throws -> ExportSaveSelection?
    typealias Prepare = @MainActor (ViewerExportOperation, URL, EditRecipe, AccessRequest) async throws -> ExportOptionsModel
    typealias Current = @MainActor () -> Bool
    typealias Completion = @MainActor (Result) -> Void

    private(set) var isBusy = false
    private(set) var activeSheet: ExportOptionsSheet?

    init(window: NSWindow, leases: any AccessLeasing, engine: any ExportEngine = ExportEncoder(),
         writer: ExportWriter? = nil, destination: Destination? = nil, prepare: Prepare? = nil) {}

    @discardableResult
    func start(source: URL, recipe: EditRecipe, access: AccessRequest,
               isCurrent: @escaping Current, completion: @escaping Completion) -> Bool {
        false
    }
}
