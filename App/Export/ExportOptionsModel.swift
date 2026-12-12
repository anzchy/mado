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

    private struct EstimateRequest {
        let generation: UInt64
        let options: ExportOptions
    }

    let source: URL
    let recipe: EditRecipe
    let inspection: ExportInspection
    private(set) var format: ExportFormat
    private(set) var size: ExportSize = .original
    private(set) var jpegQuality = 85
    private(set) var metadata: ExportMetadataPolicy = .removeGPS
    private(set) var estimate: ExportEstimateState = .hidden
    var activeEstimateCount: Int { inFlight.count }

    @ObservationIgnored private let estimator: Estimator
    @ObservationIgnored private var inFlight: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var queued: EstimateRequest?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var isOpen = true

    init(source: URL, recipe: EditRecipe, inspection: ExportInspection, estimator: @escaping Estimator) {
        self.source = source
        self.recipe = recipe
        self.inspection = inspection
        self.format = inspection.defaultFormat
        self.estimator = estimator
        refreshEstimate()
    }

    func dimensions(for size: ExportSize) -> ExportDimensions { inspection.dimensions(for: size) }
    var selectedDimensions: ExportDimensions { dimensions(for: size) }

    func selectedOptions() throws -> ExportOptions {
        try ExportOptions(format: format, size: size, jpegQuality: jpegQuality, metadata: metadata)
    }

    func chooseFormat(_ value: ExportFormat) {
        guard isOpen, format != value else { return }
        format = value
        refreshEstimate()
    }

    func chooseSize(_ value: ExportSize) {
        guard isOpen, size != value else { return }
        size = value
        refreshEstimate()
    }

    func chooseJPEGQuality(_ value: Int) {
        guard isOpen, (0...100).contains(value), jpegQuality != value else { return }
        jpegQuality = value
        refreshEstimate()
    }

    func chooseMetadata(_ value: ExportMetadataPolicy) {
        guard isOpen, metadata != value else { return }
        metadata = value
        refreshEstimate()
    }

    func submit() throws -> ExportSubmission {
        let submission = ExportSubmission(source: source, recipe: recipe, options: try selectedOptions())
        close()
        return submission
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        generation &+= 1
        queued = nil
        for task in inFlight.values { task.cancel() }
        estimate = .hidden
    }

    private func refreshEstimate() {
        generation &+= 1
        queued = nil
        for task in inFlight.values { task.cancel() }
        guard isOpen, format == .jpeg else { estimate = .hidden; return }
        estimate = .pending
        // All model mutations keep quality in range; an invalid value cannot reach the encoder.
        guard let options = try? selectedOptions() else { estimate = .unavailable; return }
        let request = EstimateRequest(generation: generation, options: options)
        if inFlight.count < 2 { launch(request) }
        else { queued = request } // one latest request, even while a slider produces many changes
    }

    private func launch(_ request: EstimateRequest) {
        let id = UUID()
        let source = self.source, recipe = self.recipe, estimator = self.estimator
        let task = Task.detached(priority: .utility) { [weak self] in
            let bytes = try? await estimator(source, recipe, request.options)
            await self?.finished(id: id, generation: request.generation, bytes: bytes)
        }
        inFlight[id] = task
    }

    private func finished(id: UUID, generation requestGeneration: UInt64, bytes: Int?) {
        inFlight.removeValue(forKey: id)
        if isOpen, format == .jpeg, requestGeneration == generation {
            estimate = bytes.map { $0 >= 0 ? .bytes($0) : .unavailable } ?? .unavailable
        }
        if isOpen, format == .jpeg, let next = queued, inFlight.count < 2 {
            queued = nil
            launch(next)
        }
    }
}
