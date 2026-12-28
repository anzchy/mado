import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test func issue1253TextHandoffKeepsOriginatingAppForGiveBack() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-front-\(UUID())")
    let store = FileCaptureTextHandoff(directory: directory)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let front = CaptureTableRequest.FrontApp(bundleID: "test.user.app", processID: 1234)
    let request = CaptureTextRequest(createdAt: now, deadline: 110, png: Data([1]), frontApp: front)
    #expect(store.writeRequest(request))
    #expect(store.takeRequest(now: now, continuousTime: 100)?.frontApp == front)
}
