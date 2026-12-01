import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #977 (device run v003-batch-1202, a3-thumb-warp-click-2..4; signed main 641c94f1): ⌃⌥3 over Warp, hover the
// Capture Thumbnail, click 识别表格, click Cancel on 云识别已关闭: the front went to Google Chrome, the app of the
// preceding runs, not Warp (0/3; with Chrome before it passed 2/2). The full-screen Capture never noted the app in
// front, and at the click the helper itself is in front, so the table request named the helper's older note. The
// thumbnail now carries the app noted when its Capture started and hands it with the image.

private actor Screen977: CaptureScreenPort {
    func captureCurrentDisplayPNG() async throws -> Data { Data([1]) }
    func capturePNG(request: CaptureRequest) async throws -> Data { Data([1]) }
}

private actor Files977: CaptureFilePort {
    func writeNewPNG(_ data: Data, named: String) throws -> URL { URL(fileURLWithPath: "/tmp/issue977/\(named)") }
}

private actor Clipboard977: CaptureClipboardPort {
    func writePNG(_ png: Data) -> Bool { true }
}

private actor Trash977: CaptureTrashPort {
    func moveToTrash(_ url: URL) throws {}
}

private func role977(_ app: App973) -> FrontAppRole {
    switch app.name {
    case "Mado": .mado
    case "Mado Capture Bar": .captureHelper
    default: .other
    }
}

/// Mado's side: the #878 rig with the production remember/watch factories; a request's app is found by bundle ID.
@MainActor private final class Front977 {
    let note = FrontAppNote<App973>(role: role977)
    var frontmost: App973?
    var activate: (@MainActor (App973) -> Void)?
    var running: [String: App973] = [:]

    init(_ rig: Rig878Run) {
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

    func named(_ name: String) -> CaptureTableRequest.FrontApp {
        if running[name] == nil { running[name] = App973(name) }
        return CaptureTableRequest.FrontApp(bundleID: name, processID: 1)
    }

    func becomesActive(_ name: String) {
        if running[name] == nil { running[name] = App973(name) }
        let app = running[name]!
        note.activated(app)
        frontmost = app
        activate?(app)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue977ThumbnailRecogniseTableCancelGivesTheFrontToTheAppTheCaptureStartedIn() async throws {
    _ = NSApplication.shared
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front977(rig)
    // The preceding run was over Chrome: Mado's own note and the helper's older note both say Chrome.
    front.becomesActive("Google Chrome")
    front.becomesActive("Mado Capture Bar")
    front.becomesActive("Google Chrome")
    // ⌃⌥3 over Warp: the Capture's thumbnail carries Warp, the app in front when the Capture started.
    front.becomesActive("Warp")
    let state = CaptureThumbnailState(png: try png878(), savedURL: nil, clipboard: .copied,
                                      folderDisplay: "~/Downloads")
    let model = CaptureThumbnailModel(state: state, session: CaptureSession(screen: Screen977(), files: Files977()),
                                      clipboard: Clipboard977(), trash: Trash977())
    var handed: [(png: Data, front: CaptureTableRequest.FrontApp?)] = []
    let controller = CaptureThumbnailController(model: model, visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1055),
                                                localize: { $0 }, startsTimer: false, frontApp: front.named("Warp"),
                                                recogniseTable: { png, _, app in handed.append((png, app)) })
    defer { controller.close() }
    controller.show()
    controller.pointerEntered()
    // The click on 识别表格 brings the helper to the front (a3-thumb-warp-click-2.fw.log: Warp → Mado Capture Bar).
    front.becomesActive("Mado Capture Bar")
    let button = try #require((controller.view as! CaptureThumbnailView).actionButtons
        .first { $0.identifier?.rawValue == "recogniseTable" })
    button.performClick(nil)
    for _ in 0..<500 where handed.isEmpty { await Task.yield() }
    let sent = try #require(handed.first)
    #expect(sent.front == front.named("Warp"), "the thumbnail hands the app its Capture started in")
    // Mado takes the request the helper writes with that app, and the user clicks Cancel on 云识别已关闭.
    try await rig.send(.image, image: sent.png, frontApp: sent.front)
    front.becomesActive("Mado")
    #expect(rig.guides.count == 1, "Cloud Recognition is off")
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Warp"])
}
