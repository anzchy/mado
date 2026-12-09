import CryptoKit
import Foundation
import Testing
import MadoCore
@testable import MadoInfrastructure

// #1059 (P5-04 T2, EDIT-03): the safe export write. Real files in a temporary folder; failures are injected
// between the writer's steps.

private actor ExportLeases: AccessLeasing {
    private(set) var acquired = 0, released = 0
    private(set) var requests: [AccessRequest] = []
    var held: Int { acquired - released }
    private var failure: (any Error)?
    func failAcquire(_ error: any Error) { failure = error }
    func acquire(_ request: AccessRequest) throws -> AccessLease {
        requests.append(request)
        if let failure { throw failure }
        acquired += 1
        switch request {
        case .root(let id, let file): return AccessLease(url: file.deletingLastPathComponent(), rootID: id)
        case .fileGrant(let file): return AccessLease(url: file, rootID: nil)
        }
    }
    func release(_ lease: AccessLease) { released += 1 }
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
    #expect(await leases.requests == [fixture.access(target)])
    let (held, taken) = (await leases.held, await leases.acquired)
    #expect(held == 0 && taken == 1)
}

@Test(.timeLimit(.minutes(2))) func exportWriterReplacesOtherFile() async throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let other = try fixture.other()
    let url = try await ExportWriter(leases: ExportLeases()).write(exported, to: other, source: fixture.source, intent: .create,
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
    #expect(await leases.requests.isEmpty)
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
                    try await writer.write(exported, to: target, source: fixture.source, intent: .create, access: fixture.access(target))
                }
                #expect(listing(fixture.folder) == before, "\(label)")
                if let temp = log.url(at: .tempCreate) {
                    #expect(!FileManager.default.fileExists(atPath: temp.path), "\(label): temp left")
                    #expect(!FileManager.default.fileExists(atPath: temp.deletingLastPathComponent().path),
                            "\(label): scratch folder left")
                }
                let (taken, given) = (await leases.acquired, await leases.released)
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
            try await writer.write(exported, to: target, source: fixture.source, intent: .create, access: nil)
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
    let writer = ExportWriter(leases: ExportLeases()) { step, _ in
        if step == .identityCheck {
            try FileManager.default.removeItem(at: other)
            try FileManager.default.linkItem(at: source, to: other)
        }
    }
    await #expect(throws: ExportWriteError.sourceIsTarget) {
        try await writer.write(exported, to: other, source: source, intent: .create, access: nil)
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
            try await ExportWriter(leases: ExportLeases()).write(exported, to: target, source: fixture.source, intent: .create,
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
    await leases.failAcquire(FileAccessError.needsReconnection(fixture.rootID))
    let target = try fixture.other()
    let before = listing(fixture.folder)
    await #expect(throws: ExportWriteError.accessLost) {
        try await ExportWriter(leases: leases).write(exported, to: target, source: fixture.source, intent: .create,
                                                     access: fixture.access(target))
    }
    #expect(listing(fixture.folder) == before)
    #expect(await leases.released == 0)
}

@Test(.timeLimit(.minutes(2))) func exportWriterWritesOnlyInsideLease() async throws {
    for replace in [false, true] {
        let fixture = try ExportFixture(); defer { fixture.cleanup() }
        let target = try replace ? fixture.other() : fixture.named("photo-edited.jpg")
        let leases = ExportLeases()
        let log = ExportStepLog()
        let writer = ExportWriter(leases: leases) { step, url in
            if [.tempCreate, .write, .move].contains(step), await leases.held > 0 { log.append(step, url) }
        }
        _ = try await writer.write(exported, to: target, source: fixture.source, intent: .create, access: fixture.access(target))
        #expect(log.steps == [.tempCreate, .write, .move], "replace=\(replace)")
        let (held, taken) = (await leases.held, await leases.acquired)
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
