import Foundation
import Observation
import MadoCore
import MadoApplication

enum ExportEstimateState: Equatable {
    case hidden, pending, bytes(Int), unavailable
}

struct ExportSubmission: Sendable {
    let source: URL
    let recipe: EditRecipe
    let options: ExportOptions
}

/// One export sheet owns one inspected source and one set of transient choices.
@Observable @MainActor final class ExportOptionsModel {
    typealias Estimator = @Sendable (URL, EditRecipe, ExportOptions) async throws -> Int

    let source: URL
    let recipe: EditRecipe
    let inspection: ExportInspection
    private(set) var format: ExportFormat = .jpeg
    private(set) var size: ExportSize = .original
    private(set) var jpegQuality = 85
    private(set) var metadata: ExportMetadataPolicy = .removeGPS
    private(set) var estimate: ExportEstimateState = .hidden
    var activeEstimateCount: Int { 0 }

    init(source: URL, recipe: EditRecipe, inspection: ExportInspection, estimator: @escaping Estimator) {
        self.source = source
        self.recipe = recipe
        self.inspection = inspection
    }

    func dimensions(for size: ExportSize) -> ExportDimensions { .init(width: 0, height: 0) }
    var selectedDimensions: ExportDimensions { .init(width: 0, height: 0) }
    func selectedOptions() throws -> ExportOptions { try ExportOptions(format: .jpeg) }
    func chooseFormat(_ format: ExportFormat) {}
    func chooseSize(_ size: ExportSize) {}
    func chooseJPEGQuality(_ quality: Int) {}
    func chooseMetadata(_ policy: ExportMetadataPolicy) {}
    func submit() throws -> ExportSubmission { ExportSubmission(source: source, recipe: recipe, options: try selectedOptions()) }
    func close() {}
}
