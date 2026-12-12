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

private func exportLeaseSource(_ request: AccessRequest, _ lease: AccessLease) -> URL {
    switch request {
    case .root(_, let file): file
    case .fileGrant: lease.resolvedFileURL ?? lease.url
    }
}

/// One captured export, independent of later Viewer selection or menu state.
@MainActor final class ViewerExportOperation {
    typealias DestinationChooser = @MainActor (URL, ExportFormat) async throws -> ExportSaveSelection?

    private let leases: any AccessLeasing
    private let engine: any ExportEngine
    private let writer: ExportWriter
    private let chooser: DestinationChooser

    init(leases: any AccessLeasing, engine: any ExportEngine = ExportEncoder(),
         writer: ExportWriter? = nil, chooser: DestinationChooser? = nil) {
        self.leases = leases
        self.engine = engine
        self.writer = writer ?? ExportWriter(leases: leases)
        self.chooser = chooser ?? Self.nativeDestination
    }

    func prepare(source: URL, recipe: EditRecipe, access: AccessRequest) async throws -> ExportOptionsModel {
        guard Self.matches(source, access) else { throw ViewerExportOperationError.sourceMismatch }
        let leases = self.leases, engine = self.engine
        let inspection: ExportInspection
        do {
            inspection = try await leases.withLease(access) { lease in
                let file = exportLeaseSource(access, lease)
                do {
                    return try await Task.detached(priority: .userInitiated) {
                        try engine.inspect(source: file, recipe: recipe)
                    }.value
                } catch let error as ExportEngineError {
                    throw ViewerExportOperationError.inspectFailed(error)
                }
            }
        } catch let error as ViewerExportOperationError { throw error }
        catch is CancellationError { throw ViewerExportOperationError.cancelled }
        catch { throw ViewerExportOperationError.accessLost }
        return ExportOptionsModel(source: source, recipe: recipe, inspection: inspection,
                                  estimator: { [weak self] _, _, options in
            guard let self else { throw ViewerExportOperationError.accessLost }
            return try await self.estimate(source: source, recipe: recipe, options: options, access: access)
        })
    }

    func estimate(source: URL, recipe: EditRecipe, options: ExportOptions,
                  access: AccessRequest) async throws -> Int {
        guard Self.matches(source, access) else { throw ViewerExportOperationError.sourceMismatch }
        let leases = self.leases, engine = self.engine
        do {
            return try await leases.withLease(access) { lease in
                let file = exportLeaseSource(access, lease)
                do {
                    return try await Task.detached(priority: .utility) {
                        try engine.estimateBytes(source: file, recipe: recipe, options: options)
                    }.value
                } catch let error as ExportEngineError {
                    throw ViewerExportOperationError.estimateFailed(error)
                }
            }
        } catch let error as ViewerExportOperationError { throw error }
        catch is CancellationError { throw ViewerExportOperationError.cancelled }
        catch { throw ViewerExportOperationError.accessLost }
    }

    /// Returns nil only when the native destination selection was canceled.
    func run(_ submission: ExportSubmission, access: AccessRequest) async throws -> URL? {
        guard Self.matches(submission.source, access) else { throw ViewerExportOperationError.sourceMismatch }
        // A single source scope spans the native panel, encoding and the writer's final source check.
        // Inspection/estimation use withLease; this phase retains its lease explicitly across the MainActor chooser.
        let lease: AccessLease
        do { lease = try await leases.acquire(access) }
        catch is CancellationError { throw ViewerExportOperationError.cancelled }
        catch { throw ViewerExportOperationError.accessLost }
        do {
            try Task.checkCancellation()
            let file = exportLeaseSource(access, lease)
            let selection: ExportSaveSelection?
            do { selection = try await chooser(file, submission.options.format) }
            catch is CancellationError { throw ViewerExportOperationError.cancelled }
            catch { throw ViewerExportOperationError.destinationFailed }
            guard let selection else {
                await leases.release(lease)
                return nil
            }
            try Task.checkCancellation()
            let engine = self.engine, recipe = submission.recipe, options = submission.options
            let encoded: EncodedExport
            do {
                encoded = try await Task.detached(priority: .userInitiated) {
                    try engine.encode(source: file, recipe: recipe, options: options)
                }.value
            } catch let error as ExportEngineError {
                throw ViewerExportOperationError.encodeFailed(error)
            }
            try Task.checkCancellation()
            let result: URL
            do {
                result = try await writer.write(encoded.data, to: selection.url, source: file,
                                                intent: selection.intent, access: nil)
            } catch let error as ExportWriteError {
                throw ViewerExportOperationError.writeFailed(error)
            }
            await leases.release(lease)
            return result
        } catch {
            await leases.release(lease)
            if let error = error as? ViewerExportOperationError { throw error }
            if error is CancellationError { throw ViewerExportOperationError.cancelled }
            throw ViewerExportOperationError.accessLost
        }
    }

    private static func matches(_ source: URL, _ access: AccessRequest) -> Bool {
        let requested: URL
        switch access {
        case .root(_, let file), .fileGrant(let file): requested = file
        }
        return source.standardizedFileURL == requested.standardizedFileURL
    }

    private static func nativeDestination(source: URL, format: ExportFormat) async throws -> ExportSaveSelection? {
        let type: UTType = format == .png ? .png : .jpeg
        let name = source.deletingPathExtension().lastPathComponent + "-edited." +
            (type.preferredFilenameExtension ?? (format == .png ? "png" : "jpg"))
        return try await ExportSavePanel().choose(source: source, directory: source.deletingLastPathComponent(),
                                                  proposedName: name, type: type, window: nil)
    }
}
