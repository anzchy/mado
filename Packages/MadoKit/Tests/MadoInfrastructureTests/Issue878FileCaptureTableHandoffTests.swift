import Darwin
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #878 WI-3: the request and its PNG as files in the App Group container; taking them empties both in place.

/// Whether any file in the folder still holds the image's bytes (raw, or base64 inside a JSON record).
private func imageBytesLeft878(in directory: URL, png: Data) throws -> Bool {
    let base64 = Data(png.base64EncodedString().utf8)
    return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).contains { url in
        let data = (try? Data(contentsOf: url)) ?? Data()
        return data.range(of: png) != nil || data.range(of: base64) != nil
    }
}

private func folder878() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("issue878-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func issue878FileHandoffRoundTripsAndEmptiesBothFiles() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let png = Data([0x89, 0x50, 0x4E, 0x47, 9, 8, 7])
    #expect(store.take() == nil)
    let written = CaptureTableRequest(kind: .image, createdAt: now)
    store.write(written, image: png)
    let other = FileCaptureTableHandoff(directory: directory)
    let taken = try #require(other.take())
    #expect(taken.request == written)
    #expect(taken.image == png)
    #expect(other.take() == nil, "used up")
    // Emptied in place, not deleted (#684): no image bytes are left behind, in any file.
    #expect((try? Data(contentsOf: store.requestURL)) == Data())
    #expect(try imageBytesLeft878(in: directory, png: png) == false)
}

@Test func issue878SetupRequestReplacesAnEarlierImage() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: Data([1, 2, 3]))
    store.write(CaptureTableRequest(kind: .setup, createdAt: now), image: nil)
    #expect(try imageBytesLeft878(in: directory, png: Data([1, 2, 3])) == false)
    let taken = try #require(store.take())
    #expect(taken.request.kind == .setup)
    #expect(taken.image == nil)
    try Data("not json".utf8).write(to: store.requestURL)
    #expect(store.take() == nil)
    #expect((try? Data(contentsOf: store.requestURL)) == Data(), "an unreadable request is emptied")
}

@Test(.timeLimit(.minutes(2))) func issue878FileHandoffDefaultsToTheAppGroupContainer() throws {
    let shared = try #require(FileCaptureTableHandoff.shared())
    #expect(shared.directory.path.contains(CaptureBarIdentity.appGroupID))
    #expect(shared.requestURL.lastPathComponent == "captureTableRequest.json")
    #expect(shared.lockURL.lastPathComponent == "captureTableRequest.lock")
    #expect(shared.requestURL.deletingLastPathComponent() == shared.directory)
}

// #878 fix1 WI-1 (gpt F2, opus L3): the image belongs to its own request, and one request is claimed by one taker
// even across processes (a dev and a release Mado share the App Group).

@Test func issue878FileHandoffPairsEachImageWithItsOwnRequest() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = CaptureTableRequest(kind: .image, createdAt: now)
    let firstPNG = Data([0x89, 0x50, 0x4E, 0x47, 1, 1, 1])
    store.write(first, image: firstPNG)
    let firstRecord = try Data(contentsOf: store.requestURL)
    // A newer capture is written; a reader that still sees the older request must get the older image with it,
    // never the newer one.
    store.write(CaptureTableRequest(kind: .image, createdAt: now.addingTimeInterval(1)),
                image: Data([0x89, 0x50, 0x4E, 0x47, 2, 2, 2]))
    try firstRecord.write(to: store.requestURL, options: .atomic)
    let taken = try #require(store.take())
    #expect(taken.request == first)
    #expect(taken.request.nonce == first.nonce)
    #expect(taken.image == firstPNG)
}

/// Runs `body` on its own thread, so a blocking `flock` never holds a cooperative thread.
private func onThread878<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread { continuation.resume(returning: body()) }.start()
    }
}

private final class Flag878: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class Count878: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Test(.timeLimit(.minutes(2))) func issue878FileHandoffTakeAndWriteWaitForAnotherProcessClaim() async throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTableRequest(kind: .setup, createdAt: now)
    store.write(request, image: nil)
    // Another process (here: another open file description) holds the claim.
    let fd = open(store.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    #expect(fd >= 0)
    defer { close(fd) }
    #expect(flock(fd, LOCK_EX) == 0)
    let took = Flag878()
    let taking = Task { await onThread878 { let taken = store.take(); took.set(); return taken } }
    let wrote = Flag878()
    let writing = Task { await onThread878 {
        FileCaptureTableHandoff(directory: directory).write(CaptureTableRequest(kind: .setup, createdAt: now), image: nil)
        wrote.set()
    } }
    try await Task.sleep(for: .milliseconds(400))
    #expect(!took.isSet, "a take waits for the claim")
    #expect(!wrote.isSet, "a write waits for the claim")
    #expect(flock(fd, LOCK_UN) == 0)
    _ = await taking.value
    await writing.value
    #expect(took.isSet && wrote.isSet)
}

@Test(.timeLimit(.minutes(2))) func issue878OneRequestIsTakenByExactlyOneOfManyTakers() async throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for round in 0..<20 {
        FileCaptureTableHandoff(directory: directory)
            .write(CaptureTableRequest(kind: .image, createdAt: now), image: Data([0x89, UInt8(round)]))
        let wins = await onThread878 { () -> Int in
            let count = Count878()
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                if FileCaptureTableHandoff(directory: directory).take() != nil { count.add() }
            }
            return count.value
        }
        #expect(wins == 1, "round \(round)")
    }
}

// #878 fix1 WI-2 (gpt F1, opus M1): a captured region never stays behind. The helper discards its own request when
// Mado cannot take it, and anything stale, from the future or unreadable is swept.

@Test func issue878DiscardEmptiesOnlyItsOwnRequest() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let png = Data([0x89, 0x50, 0x4E, 0x47, 4, 4, 4])
    let older = CaptureTableRequest(kind: .image, createdAt: now)
    let newer = CaptureTableRequest(kind: .image, createdAt: now.addingTimeInterval(1))
    store.write(older, image: Data([0x89, 0x50, 0x4E, 0x47, 3, 3, 3]))
    store.write(newer, image: png)
    store.discard(nonce: older.nonce)
    #expect(try imageBytesLeft878(in: directory, png: png), "a newer request stays")
    store.discard(nonce: newer.nonce)
    #expect(try imageBytesLeft878(in: directory, png: png) == false)
    #expect((try? Data(contentsOf: store.requestURL)) == Data(), "emptied in place, not deleted")
    #expect(store.take() == nil)
}

@Test func issue878SweepEmptiesStaleFutureAndUnreadableRequestsOnly() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let png = Data([0x89, 0x50, 0x4E, 0x47, 5, 5, 5])
    store.write(CaptureTableRequest(kind: .image, createdAt: now.addingTimeInterval(-60)), image: png)
    store.sweep(now: now)
    #expect(try imageBytesLeft878(in: directory, png: png), "a fresh request stays")
    store.write(CaptureTableRequest(kind: .image, createdAt: now.addingTimeInterval(-60.5)), image: png)
    store.sweep(now: now)
    #expect(try imageBytesLeft878(in: directory, png: png) == false, "older than a minute")
    store.write(CaptureTableRequest(kind: .image, createdAt: now.addingTimeInterval(5)), image: png)
    store.sweep(now: now)
    #expect(try imageBytesLeft878(in: directory, png: png) == false, "from the future")
    try Data("{\"image\":\"\(png.base64EncodedString())\"".utf8).write(to: store.requestURL)
    store.sweep(now: now)
    #expect((try? Data(contentsOf: store.requestURL)) == Data(), "unreadable")
}

@Test func issue878WriteReportsAFailureAndLeavesNoImage() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The container path is taken by a plain file: nothing can be written into it.
    let blocked = directory.appendingPathComponent("blocked")
    try Data("x".utf8).write(to: blocked)
    let store = FileCaptureTableHandoff(directory: blocked)
    let png = Data([0x89, 0x50, 0x4E, 0x47, 6, 6, 6])
    #expect(store.write(CaptureTableRequest(kind: .image, createdAt: Date()), image: png) == false)
    #expect(try imageBytesLeft878(in: directory, png: png) == false)
    #expect(FileCaptureTableHandoff(directory: directory)
        .write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil))
}

// #878 fix1 WI-5 (opus M4): one public line per failure, kind and reason only: never a path, a nonce or image data.
private final class Lines878: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

@Test func issue878FileHandoffLogsFailuresWithoutPathsOrNonces() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lines = Lines878()
    let store = FileCaptureTableHandoff(directory: directory, log: { lines.add($0) })
    try Data("not json".utf8).write(to: store.requestURL)
    #expect(store.take() == nil)
    let blocked = directory.appendingPathComponent("blocked")
    try Data("x".utf8).write(to: blocked)
    let request = CaptureTableRequest(kind: .image, createdAt: Date())
    #expect(FileCaptureTableHandoff(directory: blocked, log: { lines.add($0) })
        .write(request, image: Data([0x89, 0x50])) == false)
    let all = lines.all
    #expect(all == ["capture table handoff outcome=dropped reason=unreadable",
                    "capture table handoff outcome=writeFailed reason=lock"])
    for line in all {
        #expect(!line.contains(directory.path) && !line.contains("/"))
        #expect(!line.contains(request.nonce.uuidString))
    }
}
