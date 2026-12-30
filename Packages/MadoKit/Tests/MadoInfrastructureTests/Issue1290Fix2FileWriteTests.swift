import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

// #1290 fix2 (N1): only a volume without an exclusive rename (ENOTSUP) takes another way to the final name; every other
// rename failure removes the hidden file and is thrown. On such a volume a hard link gives the whole file its final
// name in one step that never replaces a file; only a volume without hard links too writes straight to the final name,
// and a write that fails there removes its own partial file. No branch replaces an existing file.

private func issue1290Fix2Folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290fix2-\(UUID().uuidString)",
                                                                               isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func issue1290Fix2Names(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

private let issue1290Fix2Bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7) })
private let issue1290Fix2Name = "mado-20261230044000.png"

private struct Issue1290Fix2Cut: Error {}

private final class Issue1290Fix2Log: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

private func issue1290Fix2Posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

/// The system's writes, each call logged as `write hidden` / `write <name>`, `move`, `link`; `move` and `link` either
/// fail with the given error or are the system's.
private func issue1290Fix2Writing(_ log: Issue1290Fix2Log, move moveError: (any Error)?,
                                  link linkError: (any Error)?,
                                  write: (@Sendable (Data, URL) throws -> Void)? = nil) -> NewFileWriting {
    let system = NewFileWriting.system
    let write = write ?? system.write
    let moveFailure = moveError.map { $0 as NSError }
    let linkFailure = linkError.map { $0 as NSError }
    return NewFileWriting(write: { data, url in
        log.add("write \(url.lastPathComponent.hasPrefix(".") ? "hidden" : url.lastPathComponent)")
        try write(data, url)
    }, move: { from, to in
        log.add("move")
        if let moveFailure { throw moveFailure }
        try system.move(from, to)
    }, link: { from, to in
        log.add("link")
        if let linkFailure { throw linkFailure }
        try NewFileWriting.systemLink(from, to)
    })
}

// Any rename failure other than "no exclusive rename here": the hidden file goes, the failure is thrown, nothing is
// written under the final name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2OtherRenameFailuresAreThrownAndLeaveNothing() throws {
    for code in [EIO, EACCES, EINVAL, EPERM] {
        let folder = try issue1290Fix2Folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = Issue1290Fix2Log()
        let writing = issue1290Fix2Writing(log, move: issue1290Fix2Posix(code), link: nil)
        let error = #expect(throws: NSError.self) {
            try writing.create(issue1290Fix2Bytes, at: folder.appendingPathComponent(issue1290Fix2Name))
        }
        #expect(error?.domain == NSPOSIXErrorDomain && error?.code == Int(code), "errno \(code)")
        #expect(log.all == ["write hidden", "move"], "errno \(code): no other way to the final name is tried")
        #expect(try issue1290Fix2Names(folder).isEmpty, "errno \(code)")
    }
}

// No exclusive rename (ENOTSUP), hard links work: the whole file gets its final name by a link, the bytes are written
// once, to the hidden file, and the hidden name goes.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2WithoutExclusiveRenameAHardLinkNamesTheWholeFile() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix2Name)
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: nil)
    try writing.create(issue1290Fix2Bytes, at: final)
    #expect(log.all == ["write hidden", "move", "link"])
    #expect(try issue1290Fix2Names(folder) == [issue1290Fix2Name])
    #expect(try Data(contentsOf: final) == issue1290Fix2Bytes)
}

// The link onto a taken name: the existing file is untouched, the hidden file goes, the name is reported as taken.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2TheLinkNeverReplacesAnExistingFile() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix2Name)
    try Data([9]).write(to: final)
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: nil)
    #expect(throws: CaptureFileError.alreadyExists) { try writing.create(issue1290Fix2Bytes, at: final) }
    #expect(log.all == ["write hidden", "move", "link"])
    #expect(try Data(contentsOf: final) == Data([9]))
    #expect(try issue1290Fix2Names(folder) == [issue1290Fix2Name])
}

// A link failure other than "no hard links here": thrown, the hidden file goes, nothing under the final name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2OtherLinkFailuresAreThrownAndLeaveNothing() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: issue1290Fix2Posix(EIO))
    let error = #expect(throws: NSError.self) {
        try writing.create(issue1290Fix2Bytes, at: folder.appendingPathComponent(issue1290Fix2Name))
    }
    #expect(error?.code == Int(EIO))
    #expect(log.all == ["write hidden", "move", "link"])
    #expect(try issue1290Fix2Names(folder).isEmpty)
}

// Neither an exclusive rename nor hard links (a FAT volume): straight to the final name, as saves were before #1290.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2WithoutRenameOrLinkTheFileIsWrittenStraight() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix2Name)
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: POSIXError(.ENOTSUP))
    try writing.create(issue1290Fix2Bytes, at: final)
    #expect(log.all == ["write hidden", "move", "link", "write \(issue1290Fix2Name)"])
    #expect(try issue1290Fix2Names(folder) == [issue1290Fix2Name])
    #expect(try Data(contentsOf: final) == issue1290Fix2Bytes)
}

// There, a write that fails half-way removes its own partial file: nothing is left under the final name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2AStraightWriteCutOffRemovesItsPartialFile() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix2Name)
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: POSIXError(.ENOTSUP), write: { data, url in
        if url.lastPathComponent.hasPrefix(".") { return try NewFileWriting.system.write(data, url) }
        try NewFileWriting.system.write(data.prefix(data.count / 2), url)
        throw Issue1290Fix2Cut()
    })
    #expect(throws: Issue1290Fix2Cut.self) { try writing.create(issue1290Fix2Bytes, at: final) }
    #expect(log.all == ["write hidden", "move", "link", "write \(issue1290Fix2Name)"])
    #expect(try issue1290Fix2Names(folder).isEmpty)
}

// There, an existing file under the final name stays untouched and is not removed.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2AStraightWriteNeverTouchesAnExistingFile() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix2Name)
    try Data([9]).write(to: final)
    let log = Issue1290Fix2Log()
    let writing = issue1290Fix2Writing(log, move: POSIXError(.ENOTSUP), link: POSIXError(.ENOTSUP))
    #expect(throws: CaptureFileError.alreadyExists) { try writing.create(issue1290Fix2Bytes, at: final) }
    #expect(try Data(contentsOf: final) == Data([9]))
    #expect(try issue1290Fix2Names(folder) == [issue1290Fix2Name])
}

// The system link: onto a free name both names show the same file; onto a taken one it refuses and changes neither;
// any other failure is not reported as a taken name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix2TheSystemLinkNeverReplacesAFile() throws {
    let folder = try issue1290Fix2Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let link = NewFileWriting.systemLink
    let a = folder.appendingPathComponent("a")
    let b = folder.appendingPathComponent("b")
    let c = folder.appendingPathComponent("c")
    try Data([1]).write(to: a)
    try link(a, b)
    #expect(try issue1290Fix2Names(folder) == ["a", "b"])
    #expect(try Data(contentsOf: b) == Data([1]))
    try Data([2]).write(to: c)
    #expect(throws: CaptureFileError.alreadyExists) { try link(c, b) }
    #expect(try Data(contentsOf: b) == Data([1]))
    #expect(try Data(contentsOf: c) == Data([2]))
    let error = #expect(throws: (any Error).self) {
        try link(folder.appendingPathComponent("missing"), folder.appendingPathComponent("d"))
    }
    #expect(error != nil && !(error is CaptureFileError))
}
