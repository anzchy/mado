import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #878 fix1 WI-2 (gpt F1, opus M1): the helper's side of the table hand-off. A request Mado cannot take is discarded
// by the helper; one Mado never takes is discarded after the minute it is honoured for; a stale one is swept.

private func folder878S() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("issue878s-\(UUID().uuidString)",
                                                                            isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func bytesLeft878S(in directory: URL, png: Data) throws -> Bool {
    let base64 = Data(png.base64EncodedString().utf8)
    return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).contains { url in
        let data = (try? Data(contentsOf: url)) ?? Data()
        return data.range(of: png) != nil || data.range(of: base64) != nil
    }
}

private struct Unreachable878: Error {}

@MainActor private final class Rig878Send {
    let directory: URL
    let store: FileCaptureTableHandoff
    let sender: CaptureTableSender
    var posts = 0
    var woken: [CaptureTableRequest.Kind] = []
    var wakeFails = false
    var timers: [(TimeInterval, @MainActor () -> Void)] = []

    init() throws {
        directory = try folder878S()
        store = FileCaptureTableHandoff(directory: directory)
        sender = CaptureTableSender(store: store, wake: { _ in })
        sender.wake = { [unowned self] kind in
            woken.append(kind)
            if wakeFails { throw Unreachable878() }
        }
        sender.post = { [unowned self] in posts += 1 }
        sender.after = { [unowned self] delay, body in timers.append((delay, body)) }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderWritesTellsAndWakesMado() async throws {
    let rig = try Rig878Send()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 7, 7, 7])
    #expect(await rig.sender.send(.image, image: png) == nil)
    #expect(rig.posts == 1)
    #expect(rig.woken == [.image])
    let taken = try #require(rig.store.take())
    #expect(taken.request.kind == .image)
    #expect(taken.image == png)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderDiscardsItsRequestWhenMadoCannotBeReached() async throws {
    let rig = try Rig878Send()
    rig.wakeFails = true
    let png = Data([0x89, 0x50, 0x4E, 0x47, 8, 8, 8])
    #expect(await rig.sender.send(.image, image: png) == .madoUnreachable)
    #expect(try bytesLeft878S(in: rig.directory, png: png) == false)
    #expect(rig.store.take() == nil)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderDiscardsAnUntakenRequestAfterAMinuteButNotANewerOne() async throws {
    let rig = try Rig878Send()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 9, 9, 9])
    #expect(await rig.sender.send(.image, image: png) == nil)
    let (delay, expire) = try #require(rig.timers.first)
    #expect(delay == CaptureTableHandoff.freshness)
    expire()
    try await Task.sleep(for: .milliseconds(200))
    #expect(try bytesLeft878S(in: rig.directory, png: png) == false, "Mado never took it")
    // A newer request survives the older one's timer.
    let newer = Data([0x89, 0x50, 0x4E, 0x47, 10, 10, 10])
    #expect(await rig.sender.send(.image, image: newer) == nil)
    expire()
    try await Task.sleep(for: .milliseconds(200))
    #expect(try bytesLeft878S(in: rig.directory, png: newer))
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderWithoutAWrittenRequestTellsNobody() async throws {
    let rig = try Rig878Send()
    let blocked = rig.directory.appendingPathComponent("blocked")
    try Data("x".utf8).write(to: blocked)
    let sender = CaptureTableSender(store: FileCaptureTableHandoff(directory: blocked), wake: { _ in })
    var told = 0
    sender.post = { told += 1 }
    sender.wake = { _ in told += 1 }
    #expect(await sender.send(.image, image: Data([0x89, 1])) == .notWritten)
    let missing = CaptureTableSender(store: nil, wake: { _ in told += 1 })
    missing.post = { told += 1 }
    #expect(await missing.send(.setup, image: nil) == .noContainer)
    #expect(told == 0)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderSweepsAStaleRequest() async throws {
    let rig = try Rig878Send()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 11, 11, 11])
    rig.store.write(CaptureTableRequest(kind: .image, createdAt: Date().addingTimeInterval(-120)), image: png)
    await rig.sender.sweepStale()
    #expect(try bytesLeft878S(in: rig.directory, png: png) == false)
}

// #878 fix1 WI-5 (opus M4): one public line per failed send, kind and reason only.
@MainActor @Test(.timeLimit(.minutes(2))) func issue878SenderLogsEachFailureByKindOnly() async throws {
    let rig = try Rig878Send()
    var lines: [String] = []
    rig.sender.log = { lines.append($0) }
    rig.wakeFails = true
    #expect(await rig.sender.send(.setup, image: nil) == .madoUnreachable)
    let blocked = rig.directory.appendingPathComponent("blocked")
    try Data("x".utf8).write(to: blocked)
    let unwritable = CaptureTableSender(store: FileCaptureTableHandoff(directory: blocked, log: { _ in }), wake: { _ in })
    unwritable.log = { lines.append($0) }
    #expect(await unwritable.send(.image, image: Data([0x89])) == .notWritten)
    let missing = CaptureTableSender(store: nil, wake: { _ in })
    missing.log = { lines.append($0) }
    #expect(await missing.send(.setup, image: nil) == .noContainer)
    #expect(lines == ["capture table send outcome=failed kind=setup reason=madoUnreachable",
                      "capture table send outcome=failed kind=image reason=notWritten",
                      "capture table send outcome=failed kind=setup reason=noContainer"])
    #expect(lines.allSatisfy { !$0.contains("/") })
}
