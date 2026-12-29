import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #879 fix1 WI-1 (gpt F2): a second image request must never replace the image that an open first result's
// 仅识别文字（本机） uses. The helper holds each image it sends with that request's nonce. Mado names the request its
// capture run is on when the run starts; a later image the busy run drops does not change that. When the helper
// sends another image it keeps the run's image as well as the new one (two at most), and Recognise Text Only gets
// the image of the request Mado names, or nothing; never another request's.

private func png879T(_ width: Int) throws -> Data {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(rep.representation(using: .png, properties: [:]))
}

/// The helper's sender wired to the rig's Mado: the request goes into the same store and Mado takes it at once.
@MainActor private func sender879T(_ rig: Rig878Run) -> CaptureTableSender {
    let receiver = rig.receiver
    let sender = CaptureTableSender(store: rig.store, wake: { _ in await MainActor.run { receiver.receive() } })
    sender.post = {}
    sender.after = { _, _ in }
    sender.log = { _ in }
    return sender
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879TextOnlyOnTheFirstResultUsesItsOwnImageAfterASecondImageRequest() async throws {
    let rig = Rig878Run(consent: false)
    defer { rig.close() }
    var claims: [UUID] = []
    rig.receiver.claimTextOnly = { claims.append($0) }
    let sender = sender879T(rig)
    sender.currentRun = { claims.last }
    let first = try png879T(5), second = try png879T(9)
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    // A: the thumbnail's image reaches Mado, which waits for consent (busy).
    #expect(await sender.sendImage(first, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    #expect(rig.consents.count == 1)
    // B: a second thumbnail's (or the text panel's) image while A is busy; Mado drops it.
    #expect(await sender.sendImage(second, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    rig.answerConsent?(true)
    try await rig.settle()
    #expect(await rig.transport.sentImage() == first, "Mado's run is A's")
    let panel = try #require(rig.adapter.panel)
    panel.onRecogniseTextOnly()
    #expect(rig.posted == [UserDefaultsCaptureTableTextOnlyClaim.notification(for: try #require(claims.first))])
    #expect(claims.count == 1, "Mado names its run's request; the dropped B is not a run")
    // The helper recognises A's image, never B's.
    let region = sender.takeForTextOnly(claim: claims.first)
    #expect(region?.png == first)
    #expect(region?.png != second)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879HelperGivesTheHeldImageOnlyToTheRequestItWasSentWith() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    let sender = CaptureTableSender(store: rig.store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    let first = try png879T(5), second = try png879T(9)
    let frame = NSRect(x: 10, y: 20, width: 800, height: 600)
    #expect(await sender.sendImage(first, visibleFrame: frame, clipboardCount: 0) == nil)
    let firstNonce = try #require(rig.store.held?.request.nonce)
    #expect(sender.heldImage?.nonce == firstNonce, "the held image is tied to the request it went with")
    #expect(await sender.sendImage(second, visibleFrame: frame, clipboardCount: 0) == nil)
    let secondNonce = try #require(rig.store.held?.request.nonce)
    #expect(rig.store.held?.image == second)
    #expect(sender.takeForTextOnly(claim: firstNonce) == nil, "A's claim never gets B's image")
    #expect(sender.takeForTextOnly(claim: nil) == nil)
    #expect(sender.takeForTextOnly(claim: UUID()) == nil)
    let region = sender.takeForTextOnly(claim: secondNonce)
    #expect(region?.png == second)
    #expect(region?.visibleFrame == frame)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879FailureTextOnlyNamesTheRunsRequest() async throws {
    let rig = Rig878Run(content: "no table")
    defer { rig.close() }
    var claims: [UUID] = []
    rig.receiver.claimTextOnly = { claims.append($0) }
    let request = CaptureTableRequest(kind: .image, createdAt: Date())
    rig.store.write(request, image: try png878())
    rig.receiver.receive()
    try await rig.settle()
    let (alert, answer) = try #require(rig.failures.first)
    #expect(alert.buttons[2].title == "Recognise Text Only (On-device)")
    answer(.alertThirdButtonReturn)
    #expect(claims == [request.nonce])
    #expect(rig.posted == [UserDefaultsCaptureTableTextOnlyClaim.notification(for: request.nonce)])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879HelperKeepsOnlyTheRunsImageAndTheNewestOne() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    let sender = CaptureTableSender(store: rig.store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    var run: UUID?
    sender.currentRun = { run }
    let a = try png879T(3), b = try png879T(5), c = try png879T(7)
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    #expect(await sender.sendImage(a, visibleFrame: frame, clipboardCount: 0) == nil)
    let aNonce = try #require(rig.store.held?.request.nonce)
    run = aNonce
    #expect(await sender.sendImage(b, visibleFrame: frame, clipboardCount: 0) == nil)
    let bNonce = try #require(rig.store.held?.request.nonce)
    #expect(await sender.sendImage(c, visibleFrame: frame, clipboardCount: 0) == nil)
    let cNonce = try #require(rig.store.held?.request.nonce)
    #expect(sender.takeForTextOnly(claim: bNonce) == nil, "B was neither the run's nor the newest: released")
    #expect(sender.takeForTextOnly(claim: aNonce)?.png == a, "the run's own image survives later requests")
    #expect(sender.takeForTextOnly(claim: cNonce)?.png == c)
}

@Test(.timeLimit(.minutes(2))) func issue879TextOnlyClaimIsTakenOnce() throws {
    let suite = "mado.issue879.claim.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    #expect(claim.take() == nil)
    let nonce = UUID()
    claim.write(nonce)
    #expect(claim.current() == nonce)
    #expect(claim.current() == nonce, "reading the run's request leaves it")
    #expect(UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults).take() == nil,
            "a separate instance cannot take the owner's claim")
    #expect(claim.take() == nonce)
    #expect(claim.take() == nil, "used up")
}
