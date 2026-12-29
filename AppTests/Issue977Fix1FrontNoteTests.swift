import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #977 fix1 (gpt M2 / opus M1, gpt M1 / opus M2): a Capture that starts with the helper or a non-regular app in front
// kept the note of an earlier Capture, so its table request named that earlier app. The bar's buttons are on a
// non-activating panel, and on device such a click brought the helper to the front (a3-thumb-warp-click-2.fw.log:
// Warp → Mado Capture Bar at the thumbnail click), so a bar-started Capture can start that way. The helper's note now
// follows activations, as Mado's own note does (#973 fix2): with the helper or a non-regular app in front, a Capture
// names the last regular app the user was in. The rules are in CaptureFrontAppNote; the helper only feeds it.

private func front977F(_ name: String) -> CaptureFrontAppNote.Front {
    switch name {
    case "Mado Capture Bar":
        CaptureFrontAppNote.Front(bundleID: CaptureBarIdentity.bundleID, processID: 9, isHelper: true, isRegular: false)
    case "Spotlight":
        CaptureFrontAppNote.Front(bundleID: "com.apple.Spotlight", processID: 8, isHelper: false, isRegular: false)
    default:
        CaptureFrontAppNote.Front(bundleID: name, processID: Int32(name.count), isHelper: false, isRegular: true)
    }
}

private func named977F(_ name: String) -> CaptureTableRequest.FrontApp {
    CaptureTableRequest.FrontApp(bundleID: name, processID: Int32(name.count))
}

private let helper977F = front977F("Mado Capture Bar")

private actor Screen977F: CaptureScreenPort {
    func captureCurrentDisplayPNG() async throws -> Data { Data([1]) }
    func capturePNG(request: CaptureRequest) async throws -> Data { Data([1]) }
}

private actor Files977F: CaptureFilePort {
    func writeNewPNG(_ data: Data, named: String) throws -> URL { URL(fileURLWithPath: "/tmp/issue977f/\(named)") }
}

private actor Clipboard977F: CaptureClipboardPort {
    func writePNG(_ png: Data) -> Bool { true }
}

private actor Trash977F: CaptureTrashPort {
    func moveToTrash(_ url: URL) throws {}
}

/// Mado launched by the hand-off: its own note has seen no app before the helper, so only the request's app can be
/// given the front back. The #878 rig with the production remember/watch factories.
@MainActor private final class ColdMado977F {
    let note = FrontAppNote<App973>(role: { app in
        switch app.name {
        case "Mado": .mado
        case "Mado Capture Bar": .captureHelper
        default: .other
        }
    })
    var frontmost: App973?
    var activate: (@MainActor (App973) -> Void)?
    var running: [String: App973] = [:]

    init(_ rig: Rig878Run, apps: [String]) {
        for name in apps { running[name] = App973(name) }
        rig.adapter.rememberFrontmostApp = ViewerRecogniseTableAdapter.remembering(note,
            frontmost: { [unowned self] in frontmost },
            resolve: { [unowned self] front in running[front.bundleID] },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
        rig.adapter.watchFrontmostApps = ViewerRecogniseTableAdapter.watching(note,
            subscribe: { [unowned self] report in
                activate = report
                return { [unowned self] in activate = nil }
            },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
    }

    func becomesActive(_ name: String) {
        let app = running[name] ?? App973(name)
        running[name] = app
        note.activated(app)
        frontmost = app
        activate?(app)
    }
}

private func folder977F() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("issue977f-\(UUID().uuidString)",
                                                                            isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: [("Google Chrome", "Warp"), ("Warp", "Google Chrome")])
func issue977Fix1SecondCaptureStartedWithTheHelperInFrontNamesTheAppTheUserWasIn(earlier: String, user: String)
    async throws {
    _ = NSApplication.shared
    let note = CaptureFrontAppNote()
    // The earlier Capture: ⌃⌥3 over `earlier`, then its thumbnail's 识别表格 with the helper in front.
    note.activated(front977F(earlier))
    note.captureStarted(front: front977F(earlier))
    #expect(note.atCapture == named977F(earlier))
    note.activated(helper977F)
    note.tableSent(front: helper977F, capturedFrom: note.atCapture)
    // The user moves to `user`; the next Capture starts from the bar, whose click brings the helper to the front.
    note.activated(front977F(user))
    note.activated(helper977F)
    note.captureStarted(front: helper977F)
    #expect(note.atCapture == named977F(user), "the Capture names the app the user was in, not the earlier Capture's")

    // Its thumbnail carries that app; the click on 识别表格 has the helper in front.
    let state = CaptureThumbnailState(png: try png878(), savedURL: nil, clipboard: .copied,
                                      folderDisplay: "~/Downloads")
    let model = CaptureThumbnailModel(state: state, session: CaptureSession(screen: Screen977F(), files: Files977F()),
                                      clipboard: Clipboard977F(), trash: Trash977F())
    var handed: [(png: Data, front: CaptureTableRequest.FrontApp?)] = []
    let controller = CaptureThumbnailController(model: model, visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1055),
                                                localize: { $0 }, startsTimer: false, frontApp: note.atCapture,
                                                recogniseTable: { png, _, app in handed.append((png, app)) })
    defer { controller.close() }
    controller.show()
    controller.pointerEntered()
    let button = try #require((controller.view as! CaptureThumbnailView).actionButtons
        .first { $0.identifier?.rawValue == "recogniseTable" })
    button.performClick(nil)
    for _ in 0..<500 where handed.isEmpty { await Task.yield() }
    let sent = try #require(handed.first)
    note.tableSent(front: helper977F, capturedFrom: sent.front)

    // The sender writes the request with the note's app.
    let directory = try folder977F()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let sender = CaptureTableSender(store: store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    sender.frontApp = { note.atCapture }
    #expect(await sender.sendImage(sent.png, visibleFrame: .zero, clipboardCount: 0) == nil)
    let written = try #require(store.take())
    #expect(written.request.frontApp == named977F(user), "the written request names the app the user was in")

    // A Mado launched by the hand-off takes it; Cancel on 云识别已关闭 gives the front back to that app.
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let mado = ColdMado977F(rig, apps: [earlier, user])
    mado.becomesActive("Mado Capture Bar")
    try await rig.send(.image, image: written.image, frontApp: written.request.frontApp)
    mado.becomesActive("Mado")
    #expect(rig.guides.count == 1, "Cloud Recognition is off")
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return \(user)"])
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue977Fix1BarStartedSelectionAndTableRequestNameTheAppTheUserWasIn() {
    let note = CaptureFrontAppNote()
    // ⌃⌥3 over Chrome earlier; the user then works in Warp.
    note.activated(front977F("Google Chrome"))
    note.captureStarted(front: front977F("Google Chrome"))
    note.activated(front977F("Warp"))
    // The bar's 区域 (or 窗口, 识别文字) click brings the helper to the front before the selection starts.
    note.activated(helper977F)
    note.captureStarted(front: helper977F)
    #expect(note.atCapture == named977F("Warp"))
    // Its region goes to Mado for a table (截图并识别表格) with the helper still in front.
    note.tableSent(front: helper977F, capturedFrom: nil)
    #expect(note.atCapture == named977F("Warp"))
    // The bar's 识别表格 with the helper in front, and a Capture started with Spotlight in front.
    note.captureStarted(front: helper977F)
    #expect(note.atCapture == named977F("Warp"))
    note.activated(front977F("Spotlight"))
    note.captureStarted(front: front977F("Spotlight"))
    #expect(note.atCapture == named977F("Warp"))
    note.captureStarted(front: nil)
    #expect(note.atCapture == named977F("Warp"))
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue977Fix1ThumbnailClickNamesTheCapturesAppUnlessAnotherRegularAppIsInFront() {
    let note = CaptureFrontAppNote()
    // Nothing the user was in is known yet: the Capture names no app, so Mado falls back to its own note.
    note.captureStarted(front: helper977F)
    #expect(note.atCapture == nil)
    // A Capture over Warp; the user then moves to Chrome.
    note.activated(front977F("Warp"))
    note.captureStarted(front: front977F("Warp"))
    let capturedFrom = note.atCapture
    note.activated(front977F("Google Chrome"))
    note.captureStarted(front: front977F("Google Chrome"))
    // The thumbnail of the Warp Capture is clicked with the helper in front: the request names Warp.
    note.tableSent(front: helper977F, capturedFrom: capturedFrom)
    #expect(note.atCapture == named977F("Warp"))
    // Clicked with another regular app still in front (the click did not bring the helper forward): that app.
    note.tableSent(front: front977F("Notes"), capturedFrom: capturedFrom)
    #expect(note.atCapture == named977F("Notes"))
    // An app in front without a bundle ID, or a non-regular one, does not replace the Capture's app.
    note.tableSent(front: CaptureFrontAppNote.Front(bundleID: nil, processID: 5, isHelper: false, isRegular: true),
                   capturedFrom: capturedFrom)
    #expect(note.atCapture == named977F("Warp"))
    note.tableSent(front: front977F("Spotlight"), capturedFrom: capturedFrom)
    #expect(note.atCapture == named977F("Warp"))
}
