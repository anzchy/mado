import Foundation
import Testing
@testable import MadoApplication

// #878 WI-3: Mado's side of the 截图并识别表格 request: one fresh request serves one run.

private final class Memory878: CaptureTableHandoffPort, @unchecked Sendable {
    var held: (request: CaptureTableRequest, image: Data?)?
    var takes = 0
    func write(_ request: CaptureTableRequest, image: Data?) -> Bool { held = (request, image); return true }
    func discard(nonce: UUID) { if held?.request.nonce == nonce { held = nil } }
    func sweep(now: Date) {}
    func take() -> (request: CaptureTableRequest, image: Data?)? { takes += 1; defer { held = nil }; return held }
}

@Test func issue878TableRequestIsUsedOnceAndOnlyWhileFresh() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store = Memory878()
    #expect(CaptureTableHandoff.receive(store, now: now) == nil)
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(-60)), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now) == .checkSetup)
    #expect(CaptureTableHandoff.receive(store, now: now) == nil, "used up")
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(-60.5)), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now) == nil, "older than a minute")
    #expect(store.held == nil, "a stale request is removed")
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(1)), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now) == nil, "from the future")
}

@Test func issue878ImageRequestCarriesItsPNGAndNeedsOne() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store = Memory878()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    let request = CaptureTableRequest(kind: .image, createdAt: now)
    store.write(request, image: png)
    #expect(CaptureTableHandoff.receive(store, now: now) == .recognise(png, nonce: request.nonce))
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now) == nil)
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: Data())
    #expect(CaptureTableHandoff.receive(store, now: now) == nil)
    // A setup request's image, if any, is not recognised.
    store.write(CaptureTableRequest(kind: .setup, createdAt: now), image: png)
    #expect(CaptureTableHandoff.receive(store, now: now) == .checkSetup)
}

// #878 fix1 WI-5 (opus M4): every dropped request says why, by kind only, so "⌃⌥5 did nothing" can be diagnosed.
@Test func issue878ReceiveReportsWhyItDroppedARequest() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store = Memory878()
    var drops: [CaptureTableHandoff.Drop] = []
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(-61)), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now, dropped: { drops.append($0) }) == nil)
    store.write(CaptureTableRequest(kind: .setup, createdAt: now.addingTimeInterval(2)), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now, dropped: { drops.append($0) }) == nil)
    store.write(CaptureTableRequest(kind: .image, createdAt: now), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now, dropped: { drops.append($0) }) == nil)
    #expect(drops == [.stale, .future, .missingImage])
    store.write(CaptureTableRequest(kind: .setup, createdAt: now), image: nil)
    #expect(CaptureTableHandoff.receive(store, now: now, dropped: { drops.append($0) }) == .checkSetup)
    #expect(CaptureTableHandoff.receive(store, now: now, dropped: { drops.append($0) }) == nil, "nothing there")
    #expect(drops.count == 3, "a taken request and an empty store are not drops")
}

// #878 fix1 WI-3 (opus F1): Mado knows a hand-off launch by its argument, never by the executable path (argv[0]).
@Test func issue878HandoffLaunchIsRecognisedByItsArgumentOnly() {
    #expect(CaptureTableHandoff.isHandoffLaunch(["/Applications/Mado.app/Contents/MacOS/Mado",
                                                 CaptureTableHandoff.launchArgument]))
    #expect(!CaptureTableHandoff.isHandoffLaunch(["/Applications/Mado.app/Contents/MacOS/Mado"]))
    #expect(!CaptureTableHandoff.isHandoffLaunch([CaptureTableHandoff.launchArgument]), "argv[0] is not an argument")
    #expect(!CaptureTableHandoff.isHandoffLaunch([]))
}
