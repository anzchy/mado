import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #973 fix2 r1 (gpt H1): a Mado launched by the table hand-off starts with the helper in front and has seen no app
// before it, so the request itself names the app the user was in when the capture started. These tests go through
// the App Group file store and its JSON, as Mado reads a request.

private func folder973() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("issue973-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func issue973R1TheRequestNamesTheAppTheUserWasIn() throws {
    let directory = try folder973()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let warp = CaptureTableRequest.FrontApp(bundleID: "dev.warp.Warp-Stable", processID: 4242)
    let chrome = CaptureTableRequest.FrontApp(bundleID: "com.google.Chrome", processID: 777)
    let writer = FileCaptureTableHandoff(directory: directory)
    let reader = FileCaptureTableHandoff(directory: directory)

    writer.write(CaptureTableRequest(kind: .setup, createdAt: now, frontApp: warp), image: nil)
    let setup = try #require(CaptureTableHandoff.take(reader, now: now))
    #expect(setup.received == .checkSetup)
    #expect(setup.frontApp == warp)

    let png = Data([0x89, 0x50, 0x4E, 0x47, 4, 5, 6])
    let image = CaptureTableRequest(kind: .image, createdAt: now, frontApp: chrome)
    writer.write(image, image: png)
    let taken = try #require(CaptureTableHandoff.take(reader, now: now))
    #expect(taken.received == .recognise(png, nonce: image.nonce))
    #expect(taken.frontApp == chrome)

    writer.write(CaptureTableRequest(kind: .setup, createdAt: now), image: nil)
    #expect(try #require(CaptureTableHandoff.take(reader, now: now)).frontApp == nil, "a helper that knew no app")
    #expect(CaptureTableHandoff.take(reader, now: now) == nil, "used up")

    var drops: [CaptureTableHandoff.Drop] = []
    writer.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(-61), frontApp: warp), image: nil)
    #expect(CaptureTableHandoff.take(reader, now: now, dropped: { drops.append($0) }) == nil)
    #expect(drops == [.stale], "a stale request is dropped as before, with its app")
}

@Test func issue973R1ARequestFromAnEarlierHelperStillReads() throws {
    // A dev and a release build share the App Group: a request written without the app still reads, with none.
    let directory = try folder973()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nonce = UUID()
    let record: [String: Any] = ["request": ["kind": "setup", "createdAt": now.timeIntervalSinceReferenceDate,
                                             "nonce": nonce.uuidString]]
    let store = FileCaptureTableHandoff(directory: directory)
    try JSONSerialization.data(withJSONObject: record).write(to: store.requestURL)
    let taken = try #require(CaptureTableHandoff.take(store, now: now))
    #expect(taken.received == .checkSetup)
    #expect(taken.frontApp == nil)
}

@Test func issue973R1TakeWithNoDropReportStillDrops() throws {
    let directory = try folder973()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store = FileCaptureTableHandoff(directory: directory)
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(-61)), image: nil)
    #expect(CaptureTableHandoff.take(store, now: now) == nil, "stale, with no one told why")
}
