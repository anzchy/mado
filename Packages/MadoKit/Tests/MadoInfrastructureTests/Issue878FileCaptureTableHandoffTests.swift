import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #878 WI-3: the request and its PNG as files in the App Group container; taking them empties both in place.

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
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: png)
    let other = FileCaptureTableHandoff(directory: directory)
    let taken = try #require(other.take())
    #expect(taken.request == CaptureTableRequest(kind: .image, createdAt: now))
    #expect(taken.image == png)
    #expect(other.take() == nil, "used up")
    // Emptied in place, not deleted (#684): no image bytes are left behind.
    #expect((try? Data(contentsOf: store.imageURL)) == Data())
    #expect((try? Data(contentsOf: store.requestURL)) == Data())
}

@Test func issue878SetupRequestReplacesAnEarlierImage() throws {
    let directory = try folder878()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: Data([1, 2, 3]))
    store.write(CaptureTableRequest(kind: .setup, createdAt: now), image: nil)
    #expect((try? Data(contentsOf: store.imageURL)) == Data())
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
    #expect(shared.imageURL.lastPathComponent == "captureTableImage.png")
    #expect(shared.requestURL.deletingLastPathComponent() == shared.directory)
}
