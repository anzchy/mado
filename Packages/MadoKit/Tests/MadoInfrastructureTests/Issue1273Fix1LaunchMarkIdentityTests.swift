import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #1273 fix1 F2: a failed open clears only the mark it wrote. The write's time is its identity, compared under the
// file lock, so the record keeps the exact key set a 0.0.4 Mado accepts.

private func directory1273() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("capture-launch-1273-\(UUID())", isDirectory: true)
}

@Test func issue1273Fix1ClearRemovesOnlyTheMarkItWrote() throws {
    let directory = directory1273()
    defer { try? FileManager.default.removeItem(at: directory) }
    let mark = FileCaptureBackgroundLaunchMark(directory: directory)
    // Sub-second times: the identity survives the JSON round trip exactly.
    let first = Date(timeIntervalSinceReferenceDate: 820_000_000.123_456_7)
    let second = first.addingTimeInterval(0.000_001)

    #expect(mark.write(now: first))
    #expect(mark.write(now: second))
    mark.clear(writtenAt: first)
    #expect(mark.take(now: second.addingTimeInterval(1)), "another write's mark stays")

    #expect(mark.write(now: second))
    mark.clear(writtenAt: second)
    #expect(!mark.take(now: second.addingTimeInterval(1)), "its own mark goes")

    mark.clear(writtenAt: second)
    #expect(!mark.take(now: second), "clearing an empty mark leaves it empty")

    // A file that is not a mark is left as it is.
    try Data("not json".utf8).write(to: directory.appendingPathComponent(FileCaptureBackgroundLaunchMark.fileName))
    mark.clear(writtenAt: second)
    let left = try Data(contentsOf: directory.appendingPathComponent(FileCaptureBackgroundLaunchMark.fileName))
    #expect(left == Data("not json".utf8))
}

@Test func issue1273Fix1MarkKeepsTheKeySetA004MadoAccepts() throws {
    let directory = directory1273()
    defer { try? FileManager.default.removeItem(at: directory) }
    let mark = FileCaptureBackgroundLaunchMark(directory: directory)
    let now = Date(timeIntervalSinceReferenceDate: 820_000_000.5)
    #expect(mark.write(now: now))
    let data = try Data(contentsOf: directory.appendingPathComponent(FileCaptureBackgroundLaunchMark.fileName))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["version", "createdAt"])
    #expect(object["version"] as? Int == 1)

    // A 0.0.4 helper's mark, written by hand in its format, is still taken once.
    let legacy = try JSONSerialization.data(withJSONObject: ["version": 1, "createdAt": now.timeIntervalSinceReferenceDate])
    try legacy.write(to: directory.appendingPathComponent(FileCaptureBackgroundLaunchMark.fileName))
    #expect(mark.take(now: now.addingTimeInterval(1)))
    #expect(!mark.take(now: now.addingTimeInterval(1)))
}
