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
///
/// The steps follow the Annotated Copy writer: an optional lease, a temporary file created exclusively in the
/// item-replacement directory for the destination (never next to it: a save-panel grant covers only the chosen path),
/// the bytes written and synced, the source identity checked again, then an exclusive rename for a new name or
/// `replaceItemAt` for an existing other file. Any failure or cancellation before the move leaves the destination
/// folder as it was, removes the temporary file and its scratch folder, releases the lease and reports a typed reason.
public struct ExportWriter: Sendable {
    public typealias StepHook = @Sendable (ExportWriteStep, URL) async throws -> Void
    let leases: any AccessLeasing
    let stepHook: StepHook?

    public init(leases: any AccessLeasing, stepHook: StepHook? = nil) {
        self.leases = leases; self.stepHook = stepHook
    }

    /// Refuses a destination that is the source by identity (device and inode, links followed, a Finder alias
    /// resolved), or a folder. For the save panel's validation and for the writer's own checks.
    public static func checkTarget(_ destination: URL, source: URL) throws(ExportWriteError) {
        let original = try identity(of: source)
        var info = stat()
        if stat(destination.path, &info) == 0 {
            if FileIdentity(info) == original { throw .sourceIsTarget }
            if info.st_mode & S_IFMT == S_IFDIR { throw .targetIsFolder }
        }
        if let resolved = try? URL(resolvingAliasFileAt: destination, options: [.withoutUI, .withoutMounting]),
           resolved.standardizedFileURL != destination.standardizedFileURL,
           stat(resolved.path, &info) == 0, FileIdentity(info) == original {
            throw .sourceIsTarget
        }
    }

    /// `access` is the lease covering the destination (an Access Root), or nil for a save-panel choice, which the
    /// sandbox grants to the process for that path.
    public func write(_ bytes: Data, to destination: URL, source: URL,
                      access: AccessRequest?) async throws(ExportWriteError) -> URL {
        do {
            try Task.checkCancellation()
            try Self.checkTarget(destination, source: source)
            return try await leased(bytes, to: destination, source: source, access: access)
        } catch {
            throw Self.map(error)
        }
    }

    private func leased(_ bytes: Data, to destination: URL, source: URL, access: AccessRequest?) async throws -> URL {
        try await stepHook?(.leaseAcquire, destination)
        guard let access else { return try await held(bytes, to: destination, source: source) }
        let lease: AccessLease
        do { lease = try await leases.acquire(access) } catch { throw ExportWriteError.accessLost }
        do {
            let url = try await held(bytes, to: destination, source: source)
            await leases.release(lease)
            return url
        } catch {
            await leases.release(lease)
            throw error
        }
    }

    private func held(_ bytes: Data, to destination: URL, source: URL) async throws -> URL {
        var folder = stat()
        guard stat(destination.deletingLastPathComponent().path, &folder) == 0 else { throw Self.map(errno: errno) }
        guard folder.st_mode & S_IFMT == S_IFDIR else { throw ExportWriteError.folderMissing }
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: destination, create: true)
        let temp = scratch.appendingPathComponent(".\(destination.lastPathComponent).mado-tmp-\(UUID().uuidString)")
        defer {
            unlink(temp.path)
            try? FileManager.default.removeItem(at: scratch)
        }
        try Task.checkCancellation()
        try await stepHook?(.tempCreate, temp)
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else { throw Self.map(errno: errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try await stepHook?(.write, temp)
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        try Task.checkCancellation()
        try await stepHook?(.identityCheck, source)
        try Self.checkTarget(destination, source: source)
        try Task.checkCancellation()
        try await stepHook?(.move, temp)
        return try Self.move(temp, to: destination)
    }

    /// An exclusive rename for a new name; an existing other file is swapped in place by `replaceItemAt`.
    private static func move(_ temp: URL, to destination: URL) throws -> URL {
        if renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
        guard errno == EEXIST else { throw map(errno: errno) }
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        return destination
    }

    private struct FileIdentity: Equatable {
        let device: dev_t, inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private static func identity(of source: URL) throws(ExportWriteError) -> FileIdentity {
        var info = stat()
        guard stat(source.path, &info) == 0 else { throw errno == ENOENT ? .sourceMissing : map(errno: errno) }
        return FileIdentity(info)
    }

    /// The POSIX classification is the Annotated Copy writer's, so both writes report a code the same way.
    static func map(errno code: Int32) -> ExportWriteError {
        switch AnnotatedCopyWriter.map(errno: code) {
        case .permissionDenied: .permissionDenied
        case .diskFull: .diskFull
        case .folderMissing: .folderMissing
        default: .writeFailed
        }
    }

    static func map(_ error: any Error) -> ExportWriteError {
        if let typed = error as? ExportWriteError { return typed }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return map(errno: Int32(ns.code)) }
        if ns.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: ns.code) {
            case .userCancelled: return .cancelled
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly: return .permissionDenied
            case .fileWriteOutOfSpace: return .diskFull
            default: break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return map(underlying) }
        return .writeFailed
    }
}
