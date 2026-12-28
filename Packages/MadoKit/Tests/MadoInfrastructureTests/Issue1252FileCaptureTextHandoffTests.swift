import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure
import Darwin

private final class LockedLogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); defer { lock.unlock() }; lines.append(line) }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffClaimsOnceAndBindsReplyToNonce() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let png = Data([137, 80, 78, 71, 1, 2, 3])
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: png)
    #expect(store.writeRequest(request))
    #expect(store.takeRequest(now: now, continuousTime: 100) == request)
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    let wrong = CaptureTextReply(nonce: UUID(), createdAt: now, deadline: 110, outcome: .text("wrong text"))
    #expect(store.writeReply(wrong, now: now, continuousTime: 100))
    #expect(store.takeReply(nonce: request.nonce, now: now, continuousTime: 100) == nil)
    let reply = CaptureTextReply(nonce: request.nonce, createdAt: now, deadline: 110, outcome: .text("private text"))
    #expect(store.writeReply(reply, now: now, continuousTime: 100))
    #expect(store.takeReply(nonce: request.nonce, now: now, continuousTime: 100) == reply)
    #expect(store.takeReply(nonce: request.nonce, now: now, continuousTime: 100) == nil)
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffWithdrawalSurvivesTakeAndPreservesNewRequest() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    let second = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([2]))
    let third = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([3]))
    #expect(store.writeRequest(first))
    store.withdraw(first.nonce, now: now)
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    #expect(store.isWithdrawn(first.nonce))
    #expect(store.writeRequest(second))
    #expect(store.takeRequest(now: now, continuousTime: 100) == second)
    store.withdraw(second.nonce, now: now)
    #expect(store.writeRequest(third))
    #expect(store.takeRequest(now: now, continuousTime: 100) == third)
    #expect(store.isWithdrawn(first.nonce))
    #expect(store.isWithdrawn(second.nonce))
    #expect(!store.isWithdrawn(third.nonce))
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffRejectsExpiredAndFutureDeadlines() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for deadline in [99.0, 111.0, .nan, .infinity] {
        let request = CaptureTextRequest(createdAt: now, deadline: deadline, png: Data([1]))
        _ = store.writeRequest(request)
        #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    }
    let stale = CaptureTextRequest(createdAt: now.addingTimeInterval(-61), deadline: 105, png: Data([1]))
    #expect(store.writeRequest(stale))
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffLaunchClearsReplyAndFilesArePrivate() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    #expect(store.writeRequest(request))
    let reply = CaptureTextReply(nonce: request.nonce, createdAt: now, deadline: 110, outcome: .text("private text"))
    #expect(store.writeReply(reply, now: now, continuousTime: 100))
    store.clearOnHelperLaunch()
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    #expect(store.takeReply(nonce: request.nonce, now: now, continuousTime: 100) == nil)
    for file in ["captureTextRequest.json", "captureTextReply.json", "captureTextRequest.lock", "captureTextReply.lock"] {
        let url = directory.appendingPathComponent(file)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffLogsOnlyClasses() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let lines = LockedLogLines()
    let store = FileCaptureTextHandoff(directory: directory, log: { lines.append($0) })
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nonce = UUID()
    let secret = "unique private text"
    _ = store.writeReply(CaptureTextReply(nonce: nonce, createdAt: now, deadline: 110, outcome: .text(secret)), now: now, continuousTime: 100)
    _ = store.takeReply(nonce: UUID(), now: now, continuousTime: 100)
    let combined = lines.snapshot().joined(separator: "\n")
    #expect(!combined.contains(secret))
    #expect(!combined.contains(nonce.uuidString))
    #expect(!combined.contains(directory.path))
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffRejectsUnknownAndNewerFormats() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    #expect(store.writeRequest(request))
    let url = directory.appendingPathComponent(FileCaptureTextHandoff.requestFileName)
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    object["unknown"] = true
    try JSONSerialization.data(withJSONObject: object).write(to: url)
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    #expect(try Data(contentsOf: url).isEmpty)
    #expect(store.writeRequest(request))
    object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    object["version"] = 3
    try JSONSerialization.data(withJSONObject: object).write(to: url)
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    #expect(try Data(contentsOf: url).isEmpty)
}

@Test(.timeLimit(.minutes(2))) func issue1253TextHandoffStillReadsVersionOneRequest() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-v1-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    #expect(store.writeRequest(request))
    let url = directory.appendingPathComponent(FileCaptureTextHandoff.requestFileName)
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    object["version"] = 1
    try JSONSerialization.data(withJSONObject: object).write(to: url)
    #expect(store.takeRequest(now: now, continuousTime: 100) == request)
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffSweepEmptiesStaleReplyAndRequest() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = now.addingTimeInterval(-61)
    let request = CaptureTextRequest(createdAt: old, deadline: 105, png: Data([1]))
    #expect(store.writeRequest(request))
    let reply = CaptureTextReply(nonce: request.nonce, createdAt: old, deadline: 105, outcome: .text("private"))
    // A past reply is rejected immediately; a malformed reply is cleared by the sweep.
    #expect(!store.writeReply(reply, now: now, continuousTime: 100))
    store.sweep(now: now)
    #expect(store.takeRequest(now: now, continuousTime: 100) == nil)
    #expect(store.takeReply(nonce: request.nonce, now: now, continuousTime: 100) == nil)
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix1HandoffUsesOnlyContinuousDeadlineAndFreshness() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 105, png: Data([1]))
    #expect(store.writeRequest(request))
    let data = try Data(contentsOf: directory.appendingPathComponent(FileCaptureTextHandoff.requestFileName))
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(fields["bootEpoch"] == nil)
    #expect(store.takeRequest(now: now, continuousTime: 100) == request)
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix1WithdrawalSurvivesHelperRestart() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    #expect(store.writeRequest(request))
    #expect(store.takeRequest(now: now, continuousTime: 100) == request)
    store.withdraw(request.nonce, now: now)
    store.clearOnHelperLaunch()
    #expect(store.isWithdrawn(request.nonce))
    #expect(!store.writeReply(CaptureTextReply(nonce: request.nonce, createdAt: now,
        deadline: 110, outcome: .text("private")), now: now, continuousTime: 100))
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffTwoCopiesServeOneRequestAtMostOnce() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(store.writeRequest(CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))))
    let claimed = await withTaskGroup(of: Int.self, returning: Int.self) { group in
        for _ in 0..<16 {
            group.addTask { store.takeRequest(now: now, continuousTime: 100) == nil ? 0 : 1 }
        }
        var total = 0
        for await value in group { total += value }
        return total
    }
    #expect(claimed == 1)
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffRejectsUnknownReplyFields() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nonce = UUID()
    let reply = CaptureTextReply(nonce: nonce, createdAt: now, deadline: 110, outcome: .text("private"))
    #expect(store.writeReply(reply, now: now, continuousTime: 100))
    let url = directory.appendingPathComponent(FileCaptureTextHandoff.replyFileName)
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    object["unknown"] = true
    try JSONSerialization.data(withJSONObject: object).write(to: url)
    #expect(store.takeReply(nonce: nonce, now: now, continuousTime: 100) == nil)
    #expect(try Data(contentsOf: url).isEmpty)
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffCoversReplyClassesAndLaunchClock() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = try #require(FileCaptureTextHandoff.shared(container: directory))
    #expect(FileCaptureTextHandoff.shared(container: nil) == nil)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = CaptureContinuousClock.seconds()
    #expect(CaptureContinuousClock.seconds() >= first)
    for outcome in [CaptureTextReplyOutcome.refused, .failure(.quota), .failure(.auth),
                    .failure(.offline), .failure(.timeout), .failure(.failure)] {
        let nonce = UUID()
        let reply = CaptureTextReply(nonce: nonce, createdAt: now, deadline: 110, outcome: outcome)
        #expect(store.writeReply(reply, now: now, continuousTime: 100))
        #expect(store.takeReply(nonce: nonce, now: now, continuousTime: 100) == reply)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffRejectsMalformedFailuresAndSweepsEveryAge() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nonce = UUID()
    let reply = CaptureTextReply(nonce: nonce, createdAt: now, deadline: 110, outcome: .failure(.quota))
    let url = directory.appendingPathComponent(FileCaptureTextHandoff.replyFileName)
    #expect(store.writeReply(reply, now: now, continuousTime: 100))
    var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    object["failure"] = "unknown"
    try JSONSerialization.data(withJSONObject: object).write(to: url)
    #expect(store.takeReply(nonce: nonce, now: now, continuousTime: 100) == nil)
    for age in [0.0, -1.0, 61.0] {
        #expect(store.writeReply(reply, now: now, continuousTime: 100))
        object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["createdAt"] = now.addingTimeInterval(-age).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        store.sweep(now: now)
        #expect(try Data(contentsOf: url).isEmpty == (age != 0))
    }
    store.withdraw(nonce, now: now)
    store.sweep(now: now.addingTimeInterval(61))
    #expect(!store.isWithdrawn(nonce))
}

@Test(.timeLimit(.minutes(2))) func issue1252TextHandoffLockFailuresFailClosedAndClearUnclaimedRequest() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]))
    let reply = CaptureTextReply(nonce: request.nonce, createdAt: now, deadline: 110, outcome: .text("private"))
    let blockedRequest = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: blockedRequest.appendingPathComponent(FileCaptureTextHandoff.requestLockFileName), withIntermediateDirectories: true)
    let first = FileCaptureTextHandoff(directory: blockedRequest)
    #expect(!first.writeRequest(request))
    #expect(first.isWithdrawn(request.nonce))
    #expect(!first.writeReply(reply, now: now, continuousTime: 100))
    let blockedReply = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: blockedReply.appendingPathComponent(FileCaptureTextHandoff.replyLockFileName), withIntermediateDirectories: true)
    let second = FileCaptureTextHandoff(directory: blockedReply)
    #expect(!second.writeRequest(request))
    let requestFile = blockedReply.appendingPathComponent(FileCaptureTextHandoff.requestFileName)
    #expect(try Data(contentsOf: requestFile).isEmpty)
}

@Test(.timeLimit(.minutes(2))) func issue1252LockedFileRetriesInterruptedWrite() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-text-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let payload = directory.appendingPathComponent("payload")
    let lock = directory.appendingPathComponent("lock")
    var writes = 0
    let file = LockedCaptureFile(payloadURL: payload, lockURL: lock, writer: { fd, bytes, count in
        writes += 1
        if writes == 1 { errno = EINTR; return -1 }
        return Darwin.write(fd, bytes, count)
    })
    #expect(file.replace(Data([1, 2, 3])))
    #expect(writes == 2)
    #expect(try Data(contentsOf: payload) == Data([1, 2, 3]))
}
