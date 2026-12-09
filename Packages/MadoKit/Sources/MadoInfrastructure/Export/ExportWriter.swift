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
    /// A new-name export found a file at the destination that appeared after the choice; that file is left alone.
    case targetExists
    /// A confirmed replace found the destination gone or no longer the file that was confirmed; nothing is replaced.
    case targetChanged
}

/// The identity (device and inode, the entry itself, links not followed) of a destination the user confirmed to replace.
public struct ExportTargetIdentity: Equatable, Sendable {
    let device: dev_t, inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

/// What the caller asked for: a new file under a name that did not exist, or replacing a confirmed existing file.
public enum ExportWriteIntent: Equatable, Sendable {
    /// Create a new file; a file that appears under the name before the move is never replaced (`targetExists`).
    case create
    /// Replace the existing file that was confirmed, and only that file (`targetChanged` otherwise).
    case replace(ExportTargetIdentity)

    /// The replace intent for the file now at `destination`, captured when the user confirms the overwrite.
    public static func replacing(_ destination: URL) throws(ExportWriteError) -> ExportWriteIntent {
        var info = stat()
        guard lstat(destination.path, &info) == 0 else {
            throw errno == ENOENT ? .targetChanged : ExportWriter.map(errno: errno)
        }
        if info.st_mode & S_IFMT == S_IFDIR { throw .targetIsFolder }
        return .replace(ExportTargetIdentity(info))
    }
}

/// The file-system operations the writer performs on the temporary file and the destination. Tests substitute them to
/// fail a real write part-way, a sync, a close or the move itself.
struct ExportFileOps: Sendable {
    var write: @Sendable (Int32, Data) throws -> Void
    var sync: @Sendable (Int32) throws -> Void
    var close: @Sendable (Int32) throws -> Void
    /// `renamex_np` with the given flags; throws `POSIXError` on failure.
    var rename: @Sendable (String, String, UInt32) throws -> Void
    /// `FileManager.replaceItemAt(_:withItemAt:)`, for a volume that cannot swap.
    var replace: @Sendable (URL, URL) throws -> Void

    static let system = ExportFileOps(
        write: { descriptor, data in
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                    guard written >= 0 else { if errno == EINTR { continue }; throw posix(errno) }
                    offset += written
                }
            }
        },
        sync: { descriptor in if fsync(descriptor) != 0 { throw posix(errno) } },
        close: { descriptor in if Darwin.close(descriptor) != 0 { throw posix(errno) } },
        rename: { from, to, flags in if renamex_np(from, to, flags) != 0 { throw posix(errno) } },
        replace: { destination, item in _ = try FileManager.default.replaceItemAt(destination, withItemAt: item) })

    /// A POSIX-domain error for `code`; `ExportWriter.map` classifies it like any other POSIX error.
    static func posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
}

/// Writes already-encoded export bytes to a user-chosen destination (ADR-007, ADR-020, #1059).
///
/// The steps follow the Annotated Copy writer: an optional lease, a temporary file created exclusively in the
/// item-replacement directory for the destination (never next to it: a save-panel grant covers only the chosen path),
/// the bytes written and synced, then the move. After the last suspension point (the `.move` hook) and immediately
/// before the move, the writer resolves the destination folder to its real path, checks again that the destination is
/// not the source or a folder and still matches the intent, and checks cancellation; nothing in between awaits.
/// `.create` moves with an exclusive rename, so a file that appears under the name is never replaced (`targetExists`).
/// `.replace` swaps the temporary file with the destination entry (`RENAME_SWAP`) and checks that the entry it moved
/// out is the confirmed one; if not, it swaps back and reports `targetChanged`. A volume that cannot swap falls back to
/// `replaceItemAt` after the same checks. Any failure or cancellation before the move leaves the destination folder as
/// it was, removes the temporary file and its scratch folder, releases the lease and reports a typed reason.
public struct ExportWriter: Sendable {
    public typealias StepHook = @Sendable (ExportWriteStep, URL) async throws -> Void
    let leases: any AccessLeasing
    let stepHook: StepHook?
    let fileOps: ExportFileOps

    public init(leases: any AccessLeasing, stepHook: StepHook? = nil) {
        self.init(leases: leases, stepHook: stepHook, fileOps: .system)
    }

    init(leases: any AccessLeasing, stepHook: StepHook?, fileOps: ExportFileOps) {
        self.leases = leases; self.stepHook = stepHook; self.fileOps = fileOps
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
           resolved.standardizedFileURL != destination.standardizedFileURL, stat(resolved.path, &info) == 0 {
            if FileIdentity(info) == original { throw .sourceIsTarget }
            if info.st_mode & S_IFMT == S_IFDIR { throw .targetIsFolder }
        }
    }

    /// `access` is the lease covering the destination (an Access Root), or nil for a save-panel choice, which the
    /// sandbox grants to the process for that path.
    /// `intent` is `.create` for a name that did not exist, or `ExportWriteIntent.replacing(destination)` captured when
    /// the user confirmed replacing the file there.
    public func write(_ bytes: Data, to destination: URL, source: URL, intent: ExportWriteIntent,
                      access: AccessRequest?) async throws(ExportWriteError) -> URL {
        do {
            try Task.checkCancellation()
            try Self.checkTarget(destination, source: source)
            try Self.checkIntent(intent, at: destination)
            return try await leased(bytes, to: destination, source: source, intent: intent, access: access)
        } catch {
            throw Self.map(error)
        }
    }

    private func leased(_ bytes: Data, to destination: URL, source: URL, intent: ExportWriteIntent,
                        access: AccessRequest?) async throws -> URL {
        try await stepHook?(.leaseAcquire, destination)
        guard let access else { return try await held(bytes, to: destination, source: source, intent: intent) }
        let lease: AccessLease
        do { lease = try await leases.acquire(access) } catch { throw ExportWriteError.accessLost }
        do {
            let url = try await held(bytes, to: destination, source: source, intent: intent)
            await leases.release(lease)
            return url
        } catch {
            await leases.release(lease)
            throw error
        }
    }

    private func held(_ bytes: Data, to destination: URL, source: URL, intent: ExportWriteIntent) async throws -> URL {
        var folder = stat()
        guard stat(destination.deletingLastPathComponent().path, &folder) == 0 else { throw Self.map(errno: errno) }
        guard folder.st_mode & S_IFMT == S_IFDIR else { throw ExportWriteError.folderMissing }
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: destination, create: true)
        let temp = scratch.appendingPathComponent(".\(destination.lastPathComponent).mado-tmp-\(UUID().uuidString)")
        var keepScratch = false
        defer {
            if !keepScratch { unlink(temp.path); try? FileManager.default.removeItem(at: scratch) }
        }
        try Task.checkCancellation()
        try await stepHook?(.tempCreate, temp)
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else { throw Self.map(errno: errno) }
        var isOpen = true
        defer { if isOpen { Darwin.close(descriptor) } }
        try await stepHook?(.write, temp)
        try fileOps.write(descriptor, bytes)
        try fileOps.sync(descriptor)
        isOpen = false
        try fileOps.close(descriptor)
        try Task.checkCancellation()
        try await stepHook?(.identityCheck, source)
        try await stepHook?(.move, temp)
        // The last suspension point is behind us: nothing below awaits, so these checks hold up to the move.
        let target = try Self.resolved(destination)
        try Self.checkTarget(target, source: source)
        try Self.checkIntent(intent, at: target)
        try Task.checkCancellation()
        try commit(temp, to: target, intent: intent, keepScratch: &keepScratch)
        return destination
    }

    /// The destination with its folder resolved to a real path, so a folder symlink retargeted later cannot redirect it.
    static func resolved(_ destination: URL) throws -> URL {
        guard let real = realpath(destination.deletingLastPathComponent().path, nil) else { throw map(errno: errno) }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appendingPathComponent(destination.lastPathComponent)
    }

    /// `.create` needs the name free; `.replace` needs the confirmed entry still there.
    static func checkIntent(_ intent: ExportWriteIntent, at destination: URL) throws(ExportWriteError) {
        var info = stat()
        let present = lstat(destination.path, &info) == 0
        guard present || errno == ENOENT else { throw map(errno: errno) }
        switch intent {
        case .create: if present { throw .targetExists }
        case .replace(let expected): if !present || ExportTargetIdentity(info) != expected { throw .targetChanged }
        }
    }

    /// The irreversible step. Synchronous: called right after the last checks.
    private func commit(_ temp: URL, to destination: URL, intent: ExportWriteIntent, keepScratch: inout Bool) throws {
        guard case .replace(let expected) = intent else {
            do { try fileOps.rename(temp.path, destination.path, UInt32(RENAME_EXCL)) } catch
                where Self.posixCode(error) == EEXIST { throw ExportWriteError.targetExists }
            return
        }
        do { try fileOps.rename(temp.path, destination.path, UInt32(RENAME_SWAP)) } catch
            where Self.cannotSwap.contains(Self.posixCode(error)) {
            try fileOps.replace(destination, temp)
            return
        }
        // `temp` now names the entry that was at the destination; it must be the file the user confirmed.
        var info = stat()
        if lstat(temp.path, &info) == 0, ExportTargetIdentity(info) == expected { return }
        do { try fileOps.rename(temp.path, destination.path, UInt32(RENAME_SWAP)) } catch {
            keepScratch = true  // `temp` holds someone else's file: never delete it.
            throw ExportWriteError.writeFailed
        }
        throw ExportWriteError.targetChanged
    }

    /// What a volume without `RENAME_SWAP` reports.
    private static let cannotSwap: [Int32?] = [ENOTSUP, EINVAL]

    /// The POSIX code of `error`, or nil for another domain.
    static func posixCode(_ error: any Error) -> Int32? {
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain ? Int32(ns.code) : nil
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
