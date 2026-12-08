import Foundation
import MadoCore

/// The file-system steps of one export write, in order; tests inject failures between them.
public enum ExportWriteStep: CaseIterable, Sendable {
    case leaseAcquire, tempCreate, write, identityCheck, move
}

/// Why an export was not written. In every case the source and any existing destination keep their bytes.
/// Typed values only; the caller (#1060) owns the wording.
public enum ExportWriteError: Error, Equatable, Sendable {
    /// The destination is the source file: the same path, a case variant, a symlink, a hard link or a Finder alias.
    case sourceIsTarget
    /// The destination is a folder (or a link or alias to one).
    case targetIsFolder
    case sourceMissing, permissionDenied, diskFull, folderMissing, accessLost, cancelled, writeFailed
}

/// Writes already-encoded export bytes to a user-chosen destination (ADR-007, ADR-020, #1059).
public struct ExportWriter: Sendable {
    public typealias StepHook = @Sendable (ExportWriteStep, URL) async throws -> Void
    let leases: any AccessLeasing
    let stepHook: StepHook?

    public init(leases: any AccessLeasing, stepHook: StepHook? = nil) {
        self.leases = leases; self.stepHook = stepHook
    }

    /// Refuses a destination that is the source by identity, or a folder. For the save panel's validation.
    public static func checkTarget(_ destination: URL, source: URL) throws(ExportWriteError) {
        throw .writeFailed // stub #1059
    }

    public func write(_ bytes: Data, to destination: URL, source: URL,
                      access: AccessRequest?) async throws(ExportWriteError) -> URL {
        throw .writeFailed // stub #1059
    }

    static func map(_ error: any Error) -> ExportWriteError {
        .writeFailed // stub #1059
    }
}
