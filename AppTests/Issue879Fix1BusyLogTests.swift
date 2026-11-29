import AppKit
import Foundation
import Testing
import MadoApplication

// #879 fix1 WI-4 (opus M3): an image request Mado takes while its capture run is busy is used up and dropped, and
// logged like the setup path: one public line with the outcome, the kind and the reason; no path, nonce or image.

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879BusyDropOfAnImageRequestLogsKindAndReasonOnly() async throws {
    let rig = Rig878Run(consent: false)
    defer { rig.close() }
    var lines: [String] = []
    rig.receiver.log = { lines.append($0) }
    try await rig.send(.image, image: try png878())
    #expect(rig.consents.count == 1, "the first run waits for consent")
    #expect(lines.isEmpty)
    let second = CaptureTableRequest(kind: .image, createdAt: Date())
    rig.store.write(second, image: try png878())
    rig.receiver.receive()
    try await rig.settle()
    #expect(lines == ["capture table image outcome=dropped reason=busy"])
    #expect(rig.store.held == nil, "the dropped request is used up")
    #expect(!lines.joined().contains(second.nonce.uuidString))
    #expect(rig.consents.count == 1, "no second run")
}
