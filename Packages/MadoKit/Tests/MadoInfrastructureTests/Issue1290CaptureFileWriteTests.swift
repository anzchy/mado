import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

// #1290 fix1: a quit from outside ends the helper after its bound, possibly while a Capture file is being written.
// Such a file is never left half written under its final name: the bytes go to a hidden file the write owns, which
// takes the final name in one step that never replaces a file.

private func issue1290Fix1Folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290fix1-\(UUID().uuidString)",
                                                                               isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func issue1290Fix1Names(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

private let issue1290Fix1Bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0) })
private let issue1290Fix1Name = "mado-20261230010203.png"

private struct Issue1290Fix1Cut: Error {}

private final class Issue1290Fix1Log: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

// A write cut off part way (the process ended, the disk filled) leaves nothing under the final name and nothing else.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1AWriteCutOffLeavesNothingUnderTheFinalName() async throws {
    let folder = try issue1290Fix1Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let writing = DownloadsCaptureFilePort.Writing(write: { data, url in
        try data.prefix(data.count / 2).write(to: url, options: .withoutOverwriting)
        throw Issue1290Fix1Cut()
    }, move: DownloadsCaptureFilePort.Writing.system.move)
    let files = DownloadsCaptureFilePort(folder: { folder }, display: { "~/Shots" }, writing: writing)
    await #expect(throws: Issue1290Fix1Cut.self) { try await files.writeNewPNG(issue1290Fix1Bytes, named: issue1290Fix1Name) }
    #expect(try issue1290Fix1Names(folder).isEmpty)
}

// While the bytes are written the final name does not exist; the written file is hidden and takes the name whole.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1TheFinalNameAppearsOnlyWithTheWholeFile() async throws {
    let folder = try issue1290Fix1Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix1Name)
    let log = Issue1290Fix1Log()
    let writing = DownloadsCaptureFilePort.Writing(write: { data, url in
        log.add("write \(url.lastPathComponent.hasPrefix(".") ? "hidden" : url.lastPathComponent)")
        log.add(FileManager.default.fileExists(atPath: final.path) ? "final exists" : "no final")
        try DownloadsCaptureFilePort.Writing.system.write(data, url)
    }, move: { from, to in
        log.add("move to \(to.lastPathComponent)")
        try DownloadsCaptureFilePort.Writing.system.move(from, to)
    })
    let files = DownloadsCaptureFilePort(folder: { folder }, display: { "~/Shots" }, writing: writing)
    let url = try await files.writeNewPNG(issue1290Fix1Bytes, named: issue1290Fix1Name)
    #expect(url.lastPathComponent == issue1290Fix1Name)
    #expect(log.all == ["write hidden", "no final", "move to \(issue1290Fix1Name)"])
    #expect(try issue1290Fix1Names(folder) == [issue1290Fix1Name])
    #expect(try Data(contentsOf: final) == issue1290Fix1Bytes)
}

// #682 stays: an existing name is never replaced, and the hidden file does not stay behind.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1AnExistingNameIsNeverReplaced() async throws {
    let folder = try issue1290Fix1Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let final = folder.appendingPathComponent(issue1290Fix1Name)
    try Data([1]).write(to: final)
    let files = DownloadsCaptureFilePort(folder: { folder }, display: { "~/Shots" })
    await #expect(throws: CaptureFileError.alreadyExists) {
        try await files.writeNewPNG(issue1290Fix1Bytes, named: issue1290Fix1Name)
    }
    #expect(try Data(contentsOf: final) == Data([1]))
    #expect(try issue1290Fix1Names(folder) == [issue1290Fix1Name])
}

// A volume without an exclusive rename (some network or FAT volumes) saves as before: straight to the final name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1AVolumeWithoutExclusiveRenameSavesAsBefore() async throws {
    let folder = try issue1290Fix1Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let writing = DownloadsCaptureFilePort.Writing(write: DownloadsCaptureFilePort.Writing.system.write,
                                                   move: { _, _ in throw POSIXError(.ENOTSUP) })
    let files = DownloadsCaptureFilePort(folder: { folder }, display: { "~/Shots" }, writing: writing)
    let url = try await files.writeNewPNG(issue1290Fix1Bytes, named: issue1290Fix1Name)
    #expect(try issue1290Fix1Names(folder) == [issue1290Fix1Name])
    #expect(try Data(contentsOf: url) == issue1290Fix1Bytes)
    await #expect(throws: CaptureFileError.alreadyExists) {
        try await files.writeNewPNG(Data([2]), named: issue1290Fix1Name)
    }
    #expect(try Data(contentsOf: url) == issue1290Fix1Bytes)
    #expect(try issue1290Fix1Names(folder) == [issue1290Fix1Name])
}

// The system rename: onto a free name it moves the file; onto a taken one it refuses and changes neither file; any
// other failure is not reported as a taken name.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1TheSystemRenameNeverReplacesAFile() throws {
    let folder = try issue1290Fix1Folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let move = DownloadsCaptureFilePort.Writing.system.move
    let a = folder.appendingPathComponent("a")
    let b = folder.appendingPathComponent("b")
    let c = folder.appendingPathComponent("c")
    try Data([1]).write(to: a)
    try move(a, b)
    #expect(try issue1290Fix1Names(folder) == ["b"])
    #expect(try Data(contentsOf: b) == Data([1]))
    try Data([2]).write(to: c)
    #expect(throws: CaptureFileError.alreadyExists) { try move(c, b) }
    #expect(try Data(contentsOf: b) == Data([1]))
    #expect(try Data(contentsOf: c) == Data([2]))
    let error = #expect(throws: (any Error).self) {
        try move(folder.appendingPathComponent("missing"), folder.appendingPathComponent("d"))
    }
    #expect(error != nil && !(error is CaptureFileError))
}
