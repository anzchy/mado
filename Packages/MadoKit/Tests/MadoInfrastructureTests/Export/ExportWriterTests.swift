import CryptoKit
import Foundation
import Testing
import MadoCore
@testable import MadoInfrastructure

// #1059 (P5-04 T2, EDIT-03): the safe export write. Real files in a temporary folder; failures are injected
// between the writer's steps.

/// Lease counts readable synchronously, so the file-operation seam can ask whether a lease is held.
private final class ExportLeases: AccessLeasing, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (acquired: 0, released: 0)
    private var recorded: [AccessRequest] = []
    private var failure: (any Error)?
    var acquired: Int { lock.withLock { counts.acquired } }
    var released: Int { lock.withLock { counts.released } }
    var held: Int { lock.withLock { counts.acquired - counts.released } }
    var requests: [AccessRequest] { lock.withLock { recorded } }
    func failAcquire(_ error: any Error) { lock.withLock { failure = error } }
    func acquire(_ request: AccessRequest) async throws -> AccessLease {
        try lock.withLock {
            recorded.append(request)
            if let failure { throw failure }
            counts.acquired += 1
        }
        switch request {
        case .root(let id, let file): return AccessLease(url: file.deletingLastPathComponent(), rootID: id)
        case .fileGrant(let file): return AccessLease(url: file, rootID: nil)
        }
    }
    func release(_ lease: AccessLease) async { lock.withLock { counts.released += 1 } }
}

private final class ExportStepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(ExportWriteStep, URL)] = []
    var steps: [ExportWriteStep] { lock.withLock { entries.map(\.0) } }
    func url(at step: ExportWriteStep) -> URL? { lock.withLock { entries.first { $0.0 == step }?.1 } }
    func append(_ step: ExportWriteStep, _ url: URL) { lock.withLock { entries.append((step, url)) } }
}

private func digest(_ url: URL) -> String {
    let data = (try? Data(contentsOf: url)) ?? Data()
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Every entry of `folder`, hidden ones included, with the SHA-256 of its bytes (links are followed).
private func listing(_ folder: URL) -> [String: String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return Dictionary(uniqueKeysWithValues: names.map { ($0, digest(folder.appendingPathComponent($0))) })
}

private func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }

/// The caller's intent for `target`: a confirmed replace of the file there now, or a new name.
private func intent(_ target: URL, replace: Bool) throws -> ExportWriteIntent {
    replace ? try ExportWriteIntent.replacing(target) : .create
}

private let exported = Data("EXPORTED-BYTES-\(UUID().uuidString)".utf8)

private struct ExportFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("mado-export-\(UUID())")
    let rootID = AccessRootID()
    var folder: URL { base.appendingPathComponent("photos") }
    var source: URL { folder.appendingPathComponent("photo.jpg") }
    let sourceBytes = Data("SOURCE-ORIGINAL-BYTES".utf8)

    init() throws {
        try FileManager.default.createDirectory(at: base.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try sourceBytes.write(to: base.appendingPathComponent("photos/photo.jpg"))
    }

    func named(_ name: String) -> URL { folder.appendingPathComponent(name) }
    func access(_ destination: URL) -> AccessRequest { .root(rootID, file: destination) }
    /// An existing other file with known old bytes.
    func other(_ name: String = "other.jpg") throws -> URL {
        let url = named(name)
        try Data("OLD-OTHER-BYTES".utf8).write(to: url)
        return url
    }
    /// A Finder alias file at `name` pointing at `target`.
    func alias(_ name: String, to target: URL) throws -> URL {
        let url = named(name)
        let data = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil,
                                           relativeTo: nil)
        try URL.writeBookmarkData(data, to: url)
        return url
    }
    func cleanup() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: base)
    }
}

/// Destinations that all name the source file: path, case variant, symlink, hard link, Finder alias, a path through
/// a symlinked folder.
private func sourceTargets(_ fixture: ExportFixture) throws -> [(String, URL)] {
    let symlink = fixture.named("link.jpg")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fixture.source)
    let hardLink = fixture.named("hard.jpg")
    try FileManager.default.linkItem(at: fixture.source, to: hardLink)
    let alias = try fixture.alias("alias.jpg", to: fixture.source)
    let linkedFolder = fixture.base.appendingPathComponent("linked-photos")
    try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: fixture.folder)
    return [("path", fixture.source), ("case", fixture.named("PHOTO.JPG")), ("symlink", symlink),
            ("hardLink", hardLink), ("alias", alias), ("folderLink", linkedFolder.appendingPathComponent("photo.jpg"))]
}

@Test(.timeLimit(.minutes(2))) func exportWriterRefusesSourceByIdentity() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let targets = try sourceTargets(fixture)
    let before = listing(fixture.folder)
    for (kind, target) in targets {
        #expect(throws: ExportWriteError.sourceIsTarget, "checkTarget \(kind)") {
            try ExportWriter.checkTarget(target, source: fixture.source)
        }
        let log = ExportStepLog()
        let writer = ExportWriter(leases: ExportLeases()) { step, url in log.append(step, url) }
        await #expect(throws: ExportWriteError.sourceIsTarget, "write \(kind)") {
            try await writer.write(exported, to: target, source: fixture.source, intent: .create, access: fixture.access(target))
        }
        #expect(!log.steps.contains(.tempCreate), "\(kind): \(log.steps)")
    }
    #expect(bytes(fixture.source) == fixture.sourceBytes)
    #expect(listing(fixture.folder) == before)
}

@Test(.timeLimit(.minutes(2))) func exportWriterRefusesSourceReachedThroughSourceSymlink() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let sourceLink = fixture.named("opened-through-link.jpg")
    try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: fixture.source)
    #expect(throws: ExportWriteError.sourceIsTarget) { try ExportWriter.checkTarget(fixture.source, source: sourceLink) }
    await #expect(throws: ExportWriteError.sourceIsTarget) {
        try await ExportWriter(leases: ExportLeases()).write(exported, to: fixture.source, source: sourceLink, intent: .create,
                                                             access: nil)
    }
    #expect(bytes(fixture.source) == fixture.sourceBytes)
}

@Test(.timeLimit(.minutes(2))) func exportWriterAcceptsOtherTargets() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let otherAlias = try fixture.alias("other-alias.jpg", to: other)
    for (kind, target) in [("new", fixture.named("photo-edited.jpg")), ("other", other), ("otherAlias", otherAlias)] {
        #expect(throws: Never.self, "\(kind)") { try ExportWriter.checkTarget(target, source: fixture.source) }
    }
}

@Test(.timeLimit(.minutes(2))) func exportWriterRefusesFolderTarget() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let folder = fixture.named("sub.jpg")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("INNER".utf8).write(to: folder.appendingPathComponent("inner.txt"))
    let link = fixture.named("sub-link.jpg")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    for target in [folder, link] {
        #expect(throws: ExportWriteError.targetIsFolder, "\(target.lastPathComponent)") {
            try ExportWriter.checkTarget(target, source: fixture.source)
        }
        await #expect(throws: ExportWriteError.targetIsFolder, "\(target.lastPathComponent)") {
            try await ExportWriter(leases: ExportLeases()).write(exported, to: target, source: fixture.source, intent: .create,
                                                                 access: nil)
        }
    }
    #expect(bytes(folder.appendingPathComponent("inner.txt")) == Data("INNER".utf8))
}

@Test(.timeLimit(.minutes(2))) func exportWriterCreatesNewFile() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let target = fixture.named("photo-edited.jpg")
    let leases = ExportLeases()
    let log = ExportStepLog()
    let url = try await ExportWriter(leases: leases) { step, url in log.append(step, url) }
        .write(exported, to: target, source: fixture.source, intent: .create, access: fixture.access(target))
    #expect(url.standardizedFileURL == target.standardizedFileURL)
    #expect(bytes(target) == exported)
    #expect(bytes(fixture.source) == fixture.sourceBytes)
    #expect(Set(listing(fixture.folder).keys) == ["photo.jpg", "photo-edited.jpg"])
    #expect(log.steps == ExportWriteStep.allCases)
    let temp = try #require(log.url(at: .tempCreate))
    #expect(temp.deletingLastPathComponent().standardizedFileURL != fixture.folder.standardizedFileURL,
            "the temporary file is not written next to the destination: \(temp.path)")
    #expect(!FileManager.default.fileExists(atPath: temp.deletingLastPathComponent().path), "scratch folder removed")
    #expect(leases.requests == [fixture.access(target)])
    let (held, taken) = (leases.held, leases.acquired)
    #expect(held == 0 && taken == 1)
}

@Test(.timeLimit(.minutes(2))) func exportWriterReplacesOtherFile() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let url = try await ExportWriter(leases: ExportLeases()).write(exported, to: other, source: fixture.source, intent: .replacing(other),
                                                                   access: fixture.access(other))
    #expect(url.standardizedFileURL == other.standardizedFileURL)
    #expect(bytes(other) == exported)
    #expect(bytes(fixture.source) == fixture.sourceBytes)
    #expect(Set(listing(fixture.folder).keys) == ["photo.jpg", "other.jpg"])
}

@Test(.timeLimit(.minutes(2))) func exportWriterWithoutAccessTakesNoLease() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let leases = ExportLeases()
    let target = fixture.named("panel-choice.png")
    _ = try await ExportWriter(leases: leases).write(exported, to: target, source: fixture.source, intent: .create, access: nil)
    #expect(bytes(target) == exported)
    #expect(leases.requests.isEmpty)
}

/// Injected failures at every step, for a new file and for replacing another file: the old bytes stay, nothing is
/// left behind, the lease is released, and the reason is typed (encode/I-O failure, full disk, cancel).
@Test(.timeLimit(.minutes(2))) func exportWriterFailureAtAnyStepKeepsOldBytes() async throws {
    let injected: [(String, any Error & Sendable, ExportWriteError)] = [
        ("EIO", POSIXError(.EIO), .writeFailed), ("ENOSPC", POSIXError(.ENOSPC), .diskFull),
        ("EDQUOT", POSIXError(.EDQUOT), .diskFull), ("cancel", CancellationError(), .cancelled),
    ]
    for replace in [false, true] {
        for failing in ExportWriteStep.allCases {
            for (name, error, expected) in injected {
                let label = "\(failing) \(name) replace=\(replace)"
                let fixture = try ExportFixture(); defer { fixture.cleanup() }
                let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
                let before = listing(fixture.folder)
                let leases = ExportLeases()
                let log = ExportStepLog()
                let writer = ExportWriter(leases: leases) { step, url in
                    log.append(step, url)
                    if step == failing { throw error }
                }
                await #expect(throws: expected, "\(label)") {
                    try await writer.write(exported, to: target, source: fixture.source, intent: intent(target, replace: replace), access: fixture.access(target))
                }
                #expect(listing(fixture.folder) == before, "\(label)")
                if let temp = log.url(at: .tempCreate) {
                    #expect(!FileManager.default.fileExists(atPath: temp.path), "\(label): temp left")
                    #expect(!FileManager.default.fileExists(atPath: temp.deletingLastPathComponent().path),
                            "\(label): scratch folder left")
                }
                let (taken, given) = (leases.acquired, leases.released)
                #expect(taken == given, "\(label)")
            }
        }
    }
}

/// A real cancellation of the writing task, after the bytes are on disk but before the move.
@Test(.timeLimit(.minutes(2))) func exportWriterHonoursTaskCancellation() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let before = listing(fixture.folder)
        let writer = ExportWriter(leases: ExportLeases()) { step, _ in
            if step == .identityCheck { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let task = Task {
            try await writer.write(exported, to: target, source: fixture.source, intent: intent(target, replace: replace), access: nil)
        }
        await #expect(throws: ExportWriteError.cancelled, "replace=\(replace)") { try await task.value }
        #expect(listing(fixture.folder) == before, "replace=\(replace)")
    }
}

@Test(.timeLimit(.minutes(2))) func exportWriterCancelledBeforeStartWritesNothing() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let target = fixture.named("photo-edited.jpg")
    let log = ExportStepLog()
    let writer = ExportWriter(leases: ExportLeases()) { step, url in log.append(step, url) }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await writer.write(exported, to: target, source: fixture.source, intent: .create, access: nil)
    }
    await #expect(throws: ExportWriteError.cancelled) { try await task.value }
    #expect(!log.steps.contains(.tempCreate))
    #expect(Set(listing(fixture.folder).keys) == ["photo.jpg"])
}

/// The destination becomes the source between the first check and the move (a hard link swapped in): refused.
@Test(.timeLimit(.minutes(2))) func exportWriterRechecksIdentityBeforeMove() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let source = fixture.source
    let confirmed = try ExportWriteIntent.replacing(other)
    let writer = ExportWriter(leases: ExportLeases()) { step, _ in
        if step == .identityCheck {
            try FileManager.default.removeItem(at: other)
            try FileManager.default.linkItem(at: source, to: other)
        }
    }
    await #expect(throws: ExportWriteError.sourceIsTarget) {
        try await writer.write(exported, to: other, source: source, intent: confirmed, access: nil)
    }
    #expect(bytes(source) == fixture.sourceBytes)
    #expect(bytes(other) == fixture.sourceBytes)
}

@Test(.timeLimit(.minutes(2))) func exportWriterSourceMissing() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let gone = fixture.named("gone.jpg")
    let target = fixture.named("photo-edited.jpg")
    await #expect(throws: ExportWriteError.sourceMissing) {
        try await ExportWriter(leases: ExportLeases()).write(exported, to: target, source: gone, intent: .create, access: nil)
    }
    let source = fixture.source
    let writer = ExportWriter(leases: ExportLeases()) { step, _ in
        if step == .identityCheck { try FileManager.default.removeItem(at: source) }
    }
    await #expect(throws: ExportWriteError.sourceMissing) {
        try await writer.write(exported, to: target, source: source, intent: .create, access: nil)
    }
    #expect(listing(fixture.folder).isEmpty)
}

@Test(.timeLimit(.minutes(2))) func exportWriterPermissionDeniedOnReadOnlyFolder() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.folder.path)
        let before = listing(fixture.folder)
        await #expect(throws: ExportWriteError.permissionDenied, "replace=\(replace)") {
            try await ExportWriter(leases: ExportLeases()).write(exported, to: target, source: fixture.source, intent: intent(target, replace: replace),
                                                                 access: nil)
        }
        #expect(listing(fixture.folder) == before, "replace=\(replace)")
    }
}

@Test(.timeLimit(.minutes(2))) func exportWriterFolderMissing() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let target = fixture.base.appendingPathComponent("gone/photo-edited.jpg")
    await #expect(throws: ExportWriteError.folderMissing) {
        try await ExportWriter(leases: ExportLeases()).write(exported, to: target, source: fixture.source, intent: .create, access: nil)
    }
}

@Test(.timeLimit(.minutes(2))) func exportWriterAcquireFailureIsAccessLost() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let leases = ExportLeases()
    leases.failAcquire(FileAccessError.needsReconnection(fixture.rootID))
    let target = try fixture.other()
    let before = listing(fixture.folder)
    await #expect(throws: ExportWriteError.accessLost) {
        try await ExportWriter(leases: leases).write(exported, to: target, source: fixture.source, intent: .replacing(target),
                                                     access: fixture.access(target))
    }
    #expect(listing(fixture.folder) == before)
    #expect(leases.released == 0)
}

@Test(.timeLimit(.minutes(2))) func exportWriterWritesOnlyInsideLease() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let leases = ExportLeases()
        let log = ExportStepLog()
        let writer = ExportWriter(leases: leases) { step, url in
            if [.tempCreate, .write, .move].contains(step), leases.held > 0 { log.append(step, url) }
        }
        _ = try await writer.write(exported, to: target, source: fixture.source, intent: intent(target, replace: replace), access: fixture.access(target))
        #expect(log.steps == [.tempCreate, .write, .move], "replace=\(replace)")
        let (held, taken) = (leases.held, leases.acquired)
        #expect(held == 0 && taken == 1, "replace=\(replace)")
    }
}

@Test(.timeLimit(.minutes(2))) func exportWriterMapsErrors() {
    for code in [EACCES, EPERM, EROFS] { #expect(ExportWriter.map(POSIXError(POSIXErrorCode(rawValue: code)!)) == .permissionDenied) }
    for code in [ENOSPC, EDQUOT] { #expect(ExportWriter.map(POSIXError(POSIXErrorCode(rawValue: code)!)) == .diskFull) }
    #expect(ExportWriter.map(POSIXError(.ENOENT)) == .folderMissing)
    #expect(ExportWriter.map(POSIXError(.EIO)) == .writeFailed)
    #expect(ExportWriter.map(CancellationError()) == .cancelled)
    let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                          userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
    #expect(ExportWriter.map(wrapped) == .diskFull)
    #expect(ExportWriter.map(CocoaError(.userCancelled)) == .cancelled)
    #expect(ExportWriter.map(CocoaError(.fileWriteNoPermission)) == .permissionDenied)
    #expect(ExportWriter.map(CocoaError(.fileWriteVolumeReadOnly)) == .permissionDenied)
    #expect(ExportWriter.map(CocoaError(.fileWriteOutOfSpace)) == .diskFull)
    #expect(ExportWriter.map(CocoaError(.fileWriteUnknown)) == .writeFailed, "an unclassified error is a write failure")
    #expect(ExportWriter.map(ExportWriteError.sourceIsTarget) == .sourceIsTarget, "typed errors pass through")
}

// MARK: - Fix round 1 (i1059-fix1): write intent, the last check at the move, real file-operation failures.

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

/// Writes `data` at `path` as a new file (a new inode), as another writer racing the export would.
private func race(_ data: Data, at path: String) {
    unlink(path)
    FileManager.default.createFile(atPath: path, contents: data)
}

private let racer = Data("RACING-WRITER-BYTES".utf8)

/// Asserts the temporary file and its scratch folder are gone and every lease was released.
private func expectClean(_ log: ExportStepLog, _ leases: ExportLeases, _ label: String) {
    if let temp = log.url(at: .tempCreate) {
        #expect(!FileManager.default.fileExists(atPath: temp.path), "\(label): temp left")
        #expect(!FileManager.default.fileExists(atPath: temp.deletingLastPathComponent().path), "\(label): scratch left")
    }
    #expect(leases.acquired == leases.released, "\(label): leases")
}

// WI-1 (gpt F1, opus M1): create versus confirmed replace.

@Test(.timeLimit(.minutes(2))) func exportWriterIntentReplacingCapturesTheExistingFile() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let confirmed = try ExportWriteIntent.replacing(other)
    #expect(confirmed != .create)
    #expect(throws: ExportWriteError.targetChanged) { try ExportWriteIntent.replacing(fixture.named("missing.jpg")) }
    let folder = fixture.named("sub")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    #expect(throws: ExportWriteError.targetIsFolder) { try ExportWriteIntent.replacing(folder) }
    try FileManager.default.removeItem(at: other)
    try Data("NEW-INODE".utf8).write(to: other)
    #expect(try ExportWriteIntent.replacing(other) != confirmed, "a different file at the same name is another identity")
}

@Test(.timeLimit(.minutes(2))) func exportWriterCreateRefusesExistingFileAtEntry() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let before = listing(fixture.folder)
    let log = ExportStepLog()
    let writer = ExportWriter(leases: ExportLeases()) { step, url in log.append(step, url) }
    await #expect(throws: ExportWriteError.targetExists) {
        try await writer.write(exported, to: other, source: fixture.source, intent: .create, access: nil)
    }
    #expect(!log.steps.contains(.tempCreate))
    #expect(listing(fixture.folder) == before)
}

/// A creator races the final move: at the move hook, and inside the move itself after the last check.
@Test(.timeLimit(.minutes(2))) func exportWriterCreateNeverReplacesArrivingFile() async throws {
    for inside in [false, true] {
        let label = inside ? "inside the move" : "at the move hook"
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = fixture.named("photo-edited.jpg")
        let leases = ExportLeases()
        let log = ExportStepLog()
        var ops = ExportFileOps.system
        let system = ops.rename
        ops.rename = { from, to, flags in
            if inside { race(racer, at: to) }
            try system(from, to, flags)
        }
        let writer = ExportWriter(leases: leases, stepHook: { step, url in
            log.append(step, url)
            if step == .move, !inside { race(racer, at: target.path) }
        }, fileOps: ops)
        await #expect(throws: ExportWriteError.targetExists, "\(label)") {
            try await writer.write(exported, to: target, source: fixture.source, intent: .create,
                                   access: fixture.access(target))
        }
        #expect(bytes(target) == racer, "\(label): the arriving file keeps its bytes")
        #expect(bytes(fixture.source) == fixture.sourceBytes)
        #expect(Set(listing(fixture.folder).keys) == ["photo.jpg", "photo-edited.jpg"], "\(label)")
        expectClean(log, leases, label)
    }
}

/// A confirmed replace applies only to the confirmed file: replaced by another file, or gone, it is not written.
@Test(.timeLimit(.minutes(2))) func exportWriterReplaceOnlyTheConfirmedFile() async throws {
    for (label, changeAt) in [("entry", ExportWriteStep?.none), ("move", .move), ("tempCreate", .tempCreate)] {
        for gone in [false, true] {
            let fixture = try ExportFixture(); defer { fixture.cleanup() }
            let other = try fixture.other()
            let confirmed = try ExportWriteIntent.replacing(other)
            let change: @Sendable () -> Void = { if gone { unlink(other.path) } else { race(racer, at: other.path) } }
            if changeAt == nil { change() }
            let leases = ExportLeases()
            let log = ExportStepLog()
            let writer = ExportWriter(leases: leases) { step, url in
                log.append(step, url)
                if step == changeAt { change() }
            }
            await #expect(throws: ExportWriteError.targetChanged, "\(label) gone=\(gone)") {
                try await writer.write(exported, to: other, source: fixture.source, intent: confirmed,
                                       access: fixture.access(other))
            }
            #expect(gone ? !FileManager.default.fileExists(atPath: other.path) : bytes(other) == racer,
                    "\(label) gone=\(gone): nothing written at the name")
            expectClean(log, leases, "\(label) gone=\(gone)")
        }
    }
}

// WI-2 (gpt F2): cancellation and identity checked after the last suspension, at the move.

@Test(.timeLimit(.minutes(2))) func exportWriterCancelAtMoveCommitsNothing() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let confirmed = try intent(target, replace: replace)
        let before = listing(fixture.folder)
        let leases = ExportLeases()
        let log = ExportStepLog()
        let writer = ExportWriter(leases: leases) { step, url in
            log.append(step, url)
            if step == .move { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let task = Task {
            try await writer.write(exported, to: target, source: fixture.source, intent: confirmed,
                                   access: fixture.access(target))
        }
        await #expect(throws: ExportWriteError.cancelled, "replace=\(replace)") { try await task.value }
        #expect(listing(fixture.folder) == before, "replace=\(replace)")
        expectClean(log, leases, "replace=\(replace)")
    }
}

/// The destination's folder is reached through a symlink that is retargeted at the source's folder during the move
/// hook: the write is refused, the source and the first folder keep their bytes.
@Test(.timeLimit(.minutes(2))) func exportWriterParentSymlinkSwapAtMoveIsRefused() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let elsewhere = fixture.base.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        if replace { try Data("OLD-OTHER-BYTES".utf8).write(to: elsewhere.appendingPathComponent("photo.jpg")) }
        let link = fixture.base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let target = link.appendingPathComponent("photo.jpg")
        let confirmed = try intent(target, replace: replace)
        let (beforeSource, beforeElsewhere) = (listing(fixture.folder), listing(elsewhere))
        let folder = fixture.folder
        let writer = ExportWriter(leases: ExportLeases()) { step, _ in
            if step == .move {
                try FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
            }
        }
        await #expect(throws: ExportWriteError.sourceIsTarget, "replace=\(replace)") {
            try await writer.write(exported, to: target, source: fixture.source, intent: confirmed, access: nil)
        }
        #expect(bytes(fixture.source) == fixture.sourceBytes, "replace=\(replace)")
        #expect(listing(fixture.folder) == beforeSource, "replace=\(replace)")
        #expect(listing(elsewhere) == beforeElsewhere, "replace=\(replace)")
    }
}

/// A hard link to the source inserted at the destination name during the move hook is refused.
@Test(.timeLimit(.minutes(2))) func exportWriterHardLinkInsertedAtMoveIsRefused() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let confirmed = try intent(target, replace: replace)
        let source = fixture.source
        let writer = ExportWriter(leases: ExportLeases()) { step, _ in
            if step == .move { unlink(target.path); try FileManager.default.linkItem(at: source, to: target) }
        }
        await #expect(throws: ExportWriteError.sourceIsTarget, "replace=\(replace)") {
            try await writer.write(exported, to: target, source: source, intent: confirmed, access: nil)
        }
        #expect(bytes(source) == fixture.sourceBytes, "replace=\(replace)")
        #expect(bytes(target) == fixture.sourceBytes, "replace=\(replace): the link was not replaced")
    }
}

/// The destination changes inside the move, after the last check (a racing writer, or a hard link to the source):
/// the replaced entry is checked and put back, and the old entry stays at the name.
@Test(.timeLimit(.minutes(2))) func exportWriterReplaceVerifiesTheEntryItMovedOut() async throws {
    for hardLink in [false, true] {
        let label = hardLink ? "hard link" : "racing writer"
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let other = try fixture.other()
        let confirmed = try ExportWriteIntent.replacing(other)
        let source = fixture.source
        let leases = ExportLeases()
        let log = ExportStepLog()
        var ops = ExportFileOps.system
        let system = ops.rename
        let calls = Counter()
        ops.rename = { from, to, flags in
            if calls.next() == 1 {
                if hardLink { unlink(to); _ = link(source.path, to) } else { race(racer, at: to) }
            }
            try system(from, to, flags)
        }
        let writer = ExportWriter(leases: leases, stepHook: { step, url in log.append(step, url) }, fileOps: ops)
        await #expect(throws: ExportWriteError.targetChanged, "\(label)") {
            try await writer.write(exported, to: other, source: source, intent: confirmed, access: fixture.access(other))
        }
        #expect(bytes(other) == (hardLink ? fixture.sourceBytes : racer), "\(label): the entry was put back")
        #expect(bytes(source) == fixture.sourceBytes, "\(label)")
        #expect(Set(listing(fixture.folder).keys) == ["photo.jpg", "other.jpg"], "\(label)")
        expectClean(log, leases, label)
    }
}

/// Putting the moved-out entry back fails: the error is reported and that entry is kept in the scratch folder rather
/// than deleted.
@Test(.timeLimit(.minutes(2))) func exportWriterKeepsTheMovedOutEntryWhenPuttingItBackFails() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let confirmed = try ExportWriteIntent.replacing(other)
    let log = ExportStepLog()
    var ops = ExportFileOps.system
    let system = ops.rename
    let calls = Counter()
    ops.rename = { from, to, flags in
        if calls.next() == 2 { throw POSIXError(.EIO) }
        race(racer, at: to)
        try system(from, to, flags)
    }
    let writer = ExportWriter(leases: ExportLeases(), stepHook: { step, url in log.append(step, url) }, fileOps: ops)
    await #expect(throws: ExportWriteError.writeFailed) {
        try await writer.write(exported, to: other, source: fixture.source, intent: confirmed, access: nil)
    }
    let temp = try #require(log.url(at: .tempCreate))
    defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
    #expect(bytes(temp) == racer, "the racing writer's file is kept, not deleted")
    #expect(bytes(fixture.source) == fixture.sourceBytes)
}

// WI-3 (gpt M1): real failures inside the file operations.

/// Failures that happen part-way through a real operation, for a new name and a confirmed replace: the old bytes
/// stay, the temporary file and scratch folder are removed, the lease is released, the reason is typed.
@Test(.timeLimit(.minutes(2))) func exportWriterRealOperationFailuresKeepOldBytes() async throws {
    let system = ExportFileOps.system
    let half: @Sendable (Int32, Data) throws -> Void = { fd, data in try system.write(fd, data.prefix(data.count / 2)) }
    let cases: [(String, ExportWriteError, @Sendable (inout ExportFileOps) -> Void)] = [
        ("partial write EIO", .writeFailed, { ops in ops.write = { fd, d in try half(fd, d); throw POSIXError(.EIO) } }),
        ("partial write ENOSPC", .diskFull, { ops in ops.write = { fd, d in try half(fd, d); throw POSIXError(.ENOSPC) } }),
        ("sync EIO", .writeFailed, { ops in ops.sync = { fd in try system.sync(fd); throw POSIXError(.EIO) } }),
        ("close EIO", .writeFailed, { ops in ops.close = { fd in try system.close(fd); throw POSIXError(.EIO) } }),
        ("move EIO", .writeFailed, { ops in ops.rename = { _, _, _ in throw POSIXError(.EIO) } }),
        ("move EDQUOT", .diskFull, { ops in ops.rename = { _, _, _ in throw POSIXError(.EDQUOT) } }),
    ]
    for replace in [false, true] {
        for (name, expected, configure) in cases {
            let label = "\(name) replace=\(replace)"
            let fixture = try ExportFixture(); defer { fixture.cleanup() }
            let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
            let confirmed = try intent(target, replace: replace)
            let before = listing(fixture.folder)
            var ops = ExportFileOps.system
            configure(&ops)
            let leases = ExportLeases()
            let log = ExportStepLog()
            let writer = ExportWriter(leases: leases, stepHook: { step, url in log.append(step, url) }, fileOps: ops)
            await #expect(throws: expected, "\(label)") {
                try await writer.write(exported, to: target, source: fixture.source, intent: confirmed,
                                       access: fixture.access(target))
            }
            #expect(listing(fixture.folder) == before, "\(label)")
            expectClean(log, leases, label)
        }
    }
}

/// i1059-fix2 (gpt F2 residual, M1): a volume that cannot swap entries atomically (`RENAME_SWAP` reports ENOTSUP or
/// EINVAL) gets no pathname-only replacement, which could overwrite a file other than the confirmed one. The replace
/// fails with `writeFailed` and the destination is left as it is: a stable destination keeps its old bytes, and an
/// entry changed at the commit boundary (a racing writer, inside the move, after the last check) keeps the racer's bytes.
@Test(.timeLimit(.minutes(2))) func exportWriterSwapUnavailableRefusesReplaceAndKeepsDestination() async throws {
    for code in [POSIXErrorCode.ENOTSUP, .EINVAL] {
        for raced in [false, true] {
            let label = "\(code) raced=\(raced)"
            let fixture = try ExportFixture(); defer { fixture.cleanup() }
            let other = try fixture.other()
            let confirmed = try ExportWriteIntent.replacing(other)
            let before = listing(fixture.folder)
            var ops = ExportFileOps.system
            let swaps = Counter()
            ops.rename = { _, to, flags in
                #expect(flags == UInt32(RENAME_SWAP), "a confirmed replace only ever swaps")
                _ = swaps.next()
                if raced { race(racer, at: to) }
                throw POSIXError(code)
            }
            let leases = ExportLeases()
            let log = ExportStepLog()
            let writer = ExportWriter(leases: leases, stepHook: { step, url in log.append(step, url) }, fileOps: ops)
            await #expect(throws: ExportWriteError.writeFailed, "\(label)") {
                try await writer.write(exported, to: other, source: fixture.source, intent: confirmed,
                                       access: fixture.access(other))
            }
            #expect(swaps.next() == 2, "\(label): the swap was attempted once")
            #expect(bytes(other) == (raced ? racer : Data("OLD-OTHER-BYTES".utf8)), "\(label): destination untouched")
            #expect(bytes(fixture.source) == fixture.sourceBytes, "\(label)")
            if !raced { #expect(listing(fixture.folder) == before, "\(label)") }
            #expect(Set(listing(fixture.folder).keys) == ["photo.jpg", "other.jpg"], "\(label): nothing left beside it")
            expectClean(log, leases, label)
        }
    }
}

/// The task is cancelled while the bytes are really being written: nothing is committed.
@Test(.timeLimit(.minutes(2))) func exportWriterCancelDuringRealWriteCommitsNothing() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let confirmed = try intent(target, replace: replace)
        let before = listing(fixture.folder)
        var ops = ExportFileOps.system
        let system = ops.write
        ops.write = { fd, data in
            try system(fd, data.prefix(data.count / 2))
            withUnsafeCurrentTask { $0?.cancel() }
            try system(fd, data.dropFirst(data.count / 2))
        }
        let leases = ExportLeases()
        let log = ExportStepLog()
        let writer = ExportWriter(leases: leases, stepHook: { step, url in log.append(step, url) }, fileOps: ops)
        let task = Task {
            try await writer.write(exported, to: target, source: fixture.source, intent: confirmed,
                                   access: fixture.access(target))
        }
        await #expect(throws: ExportWriteError.cancelled, "replace=\(replace)") { try await task.value }
        #expect(listing(fixture.folder) == before, "replace=\(replace)")
        expectClean(log, leases, "replace=\(replace)")
    }
}

/// opus L3: the lease is held inside the real write, sync, close and move, not only at the hooks.
@Test(.timeLimit(.minutes(2))) func exportWriterRealOperationsRunInsideLease() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let confirmed = try intent(target, replace: replace)
        let leases = ExportLeases()
        let outside = Counter(), inside = Counter()
        let note: @Sendable () -> Void = { _ = leases.held > 0 ? inside.next() : outside.next() }
        let system = ExportFileOps.system
        var ops = system
        ops.write = { note(); try system.write($0, $1) }
        ops.sync = { note(); try system.sync($0) }
        ops.close = { note(); try system.close($0) }
        ops.rename = { note(); try system.rename($0, $1, $2) }
        _ = try await ExportWriter(leases: leases, stepHook: nil, fileOps: ops)
            .write(exported, to: target, source: fixture.source, intent: confirmed, access: fixture.access(target))
        #expect(bytes(target) == exported, "replace=\(replace)")
        #expect(outside.next() == 1, "replace=\(replace): no operation outside the lease")
        #expect(inside.next() == 5, "replace=\(replace): write, sync, close and move ran inside the lease")
    }
}

// WI-4 (opus L1): a Finder alias to a folder is a folder target.

@Test(.timeLimit(.minutes(2))) func exportWriterRefusesAliasToFolder() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let folder = fixture.named("sub")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let alias = try fixture.alias("sub-alias.jpg", to: folder)
    let aliasBytes = bytes(alias)
    #expect(throws: ExportWriteError.targetIsFolder) { try ExportWriter.checkTarget(alias, source: fixture.source) }
    await #expect(throws: ExportWriteError.targetIsFolder) {
        try await ExportWriter(leases: ExportLeases()).write(exported, to: alias, source: fixture.source,
                                                             intent: .replacing(alias), access: nil)
    }
    #expect(bytes(alias) == aliasBytes)
}
