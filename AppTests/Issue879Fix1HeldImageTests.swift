import AppKit
import Foundation
import Testing
import MadoApplication

// #879 fix1 WI-3 (opus M2): the helper holds a table image only while it can still serve Recognise Text Only. An
// image goes when Recognise Text Only takes it, when its send fails (Mado never got it), and when a later send
// replaces it, unless it is the image of the request Mado's latest capture run started on.

private struct Unreachable879H: Error {}

private func png879H(_ width: Int) throws -> Data {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 3, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(rep.representation(using: .png, properties: [:]))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879HeldImageGoesOnceRecogniseTextOnlyTakesIt() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    let sender = CaptureTableSender(store: rig.store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    let png = try png879H(4)
    #expect(await sender.sendImage(png, visibleFrame: .zero, clipboardCount: 0) == nil)
    let nonce = try #require(sender.heldImage?.nonce)
    #expect(sender.takeForTextOnly(claim: nonce)?.png == png)
    #expect(sender.heldImage == nil, "the text panel has its own copy now; the helper keeps none")
    #expect(sender.takeForTextOnly(claim: nonce) == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879HeldImageGoesWhenItsSendFails() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    var reachable = true
    let sender = CaptureTableSender(store: rig.store, wake: { _ in if !reachable { throw Unreachable879H() } })
    sender.post = {}
    sender.after = { _, _ in }
    sender.log = { _ in }
    var run: UUID?
    sender.currentRun = { run }
    let a = try png879H(4), b = try png879H(6)
    #expect(await sender.sendImage(a, visibleFrame: .zero, clipboardCount: 0) == nil)
    let aNonce = try #require(sender.heldImage?.nonce)
    run = aNonce
    reachable = false
    #expect(await sender.sendImage(b, visibleFrame: .zero, clipboardCount: 0) == .madoUnreachable)
    #expect(sender.heldImage?.nonce == aNonce, "B never reached Mado: only the run's A is left")
    #expect(sender.takeForTextOnly(claim: aNonce)?.png == a)
    #expect(sender.heldImage == nil)
    let none = CaptureTableSender(store: nil, wake: { _ in })
    none.log = { _ in }
    #expect(await none.sendImage(b, visibleFrame: .zero, clipboardCount: 0) == .noContainer)
    #expect(none.heldImage == nil, "nothing written, nothing held")
}
