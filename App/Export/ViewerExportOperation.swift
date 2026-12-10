import AppKit
import Foundation
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure

enum ViewerExportOperationError: Error, Equatable {
    case sourceMismatch, accessLost, cancelled
    case inspectFailed(ExportEngineError), estimateFailed(ExportEngineError)
    case destinationFailed, encodeFailed(ExportEngineError), writeFailed(ExportWriteError)
}

/// One captured export, independent of later Viewer selection or menu state.
@MainActor final class ViewerExportOperation {
    typealias DestinationChooser = @MainActor (URL, ExportFormat) async throws -> ExportSaveSelection?

    init(leases: any AccessLeasing, engine: any ExportEngine = ExportEncoder(),
         writer: ExportWriter? = nil, chooser: DestinationChooser? = nil) {}

    func prepare(source: URL, recipe: EditRecipe, access: AccessRequest) async throws -> ExportOptionsModel {
        ExportOptionsModel(source: source, recipe: recipe,
                           inspection: .init(defaultFormat: .jpeg, originalDimensions: .init(width: 0, height: 0)),
                           estimator: { _, _, _ in 0 })
    }

    func estimate(source: URL, recipe: EditRecipe, options: ExportOptions,
                  access: AccessRequest) async throws -> Int { 0 }

    /// Returns nil only when the native destination selection was canceled.
    func run(_ submission: ExportSubmission, access: AccessRequest) async throws -> URL? { nil }
}
