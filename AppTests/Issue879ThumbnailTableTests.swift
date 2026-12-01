import AppKit
import Testing
import MadoApplication

// #879 WI-1 (EXT-06 T10, P7-12; ledger CAP-02, EXT-06): 识别表格 on the Capture Thumbnail's hover actions
// (state 38 `capture-thumbnail.html?hover=1`, state 40 `table-entries.html?entry=thumbnail`). It hands the Capture's own
// image to the helper's table request (the #878 hand-off), with no region selection; the clipboard, the file and the
// thumbnail's own state stay as they were.

private actor Screen879: CaptureScreenPort {
    private(set) var reads = 0
    func captureCurrentDisplayPNG() async throws -> Data { reads += 1; return Data([1]) }
    func capturePNG(request: CaptureRequest) async throws -> Data { reads += 1; return Data([1]) }
}

private actor Files879: CaptureFilePort {
    private(set) var written: [String] = []
    func writeNewPNG(_ data: Data, named: String) throws -> URL {
        written.append(named)
        return URL(fileURLWithPath: "/tmp/issue879/\(named)")
    }
}

private actor Clipboard879: CaptureClipboardPort {
    private(set) var writes = 0
    func writePNG(_ png: Data) -> Bool { writes += 1; return true }
}

private actor Trash879: CaptureTrashPort {
    private(set) var trashed: [URL] = []
    func moveToTrash(_ url: URL) throws { trashed.append(url) }
}

private let visible879 = NSRect(x: 1440, y: -200, width: 1920, height: 1055)

private func png879() -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 234, pixelsHigh: 150, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}

/// zh-Hans value from the source catalogue (the App test bundle carries none).
private func chinese879(_ key: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("App/Resources/Localizable.xcstrings"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let item = try #require((json["strings"] as? [String: Any])?[key] as? [String: Any])
    let zh = try #require((item["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])
    return try #require((zh["stringUnit"] as? [String: Any])?["value"] as? String)
}

@MainActor private final class Rig879Thumb {
    let screen = Screen879()
    let files = Files879()
    let clipboard = Clipboard879()
    let trash = Trash879()
    let model: CaptureThumbnailModel
    let controller: CaptureThumbnailController
    var sent: [(png: Data, frame: NSRect)] = []

    init(saved: Bool, png: Data = png879()) {
        _ = NSApplication.shared
        let state = CaptureThumbnailState(png: png, savedURL: saved ? URL(fileURLWithPath: "/tmp/issue879/a.png") : nil,
                                          clipboard: .copied, folderDisplay: "~/Downloads")
        let session = CaptureSession(screen: screen, files: files)
        model = CaptureThumbnailModel(state: state, session: session, clipboard: clipboard, trash: trash)
        weak var weakSelf: Rig879Thumb?
        controller = CaptureThumbnailController(model: model, visibleFrame: visible879, localize: { $0 },
                                                startsTimer: false,
                                                recogniseTable: { png, frame, _ in weakSelf?.sent.append((png, frame)) })
        weakSelf = self
    }

    var view: CaptureThumbnailView { controller.view as! CaptureThumbnailView }
    var ids: [String] { view.actionButtons.compactMap { $0.identifier?.rawValue } }
    func button(_ id: String) throws -> NSButton {
        try #require(view.actionButtons.first { $0.identifier?.rawValue == id })
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue879ThumbnailHoverShowsRecogniseTableInTheDesignOrder() throws {
    let saved = Rig879Thumb(saved: true)
    defer { saved.controller.close() }
    saved.controller.show()
    saved.controller.pointerEntered()
    #expect(saved.ids == ["copy", "annotate", "openInMado", "recogniseTable", "moveToTrash"])
    let table = try saved.button("recogniseTable")
    #expect(table.title == "Recognise Table")
    #expect(try chinese879("Recognise Table") == "识别表格", "state 38 / 40 wording")
    #expect(table.image != nil, "an icon above the name, as the other actions")
    #expect(table.imagePosition == .imageAbove)
    #expect(table.accessibilityIdentifier() == "capture.thumbnail.action.recogniseTable")
    #expect(table.superview?.isHidden == false, "on the hover overlay")
    #expect(table.frame.width > 0 && table.frame.height == CaptureThumbnailLayout.actionRowHeight)
    let unsaved = Rig879Thumb(saved: false)
    defer { unsaved.controller.close() }
    unsaved.controller.show()
    #expect(unsaved.ids == ["save", "copy", "annotate", "openInMado", "recogniseTable"])
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue879ThumbnailRecogniseTableSendsTheCapturedImageAndChangesNothingElse()
    async throws {
    let png = png879()
    let rig = Rig879Thumb(saved: false, png: png)
    defer { rig.controller.close() }
    rig.controller.show()
    rig.controller.pointerEntered()
    let before = rig.model.state
    try rig.button("recogniseTable").performClick(nil)
    for _ in 0..<500 where rig.sent.isEmpty { await Task.yield() }
    #expect(rig.sent.count == 1)
    #expect(rig.sent.first?.png == png, "the Capture's own image, not a new read")
    #expect(rig.sent.first?.frame == visible879, "the display the Capture is on, for Recognise Text Only")
    for _ in 0..<50 { await Task.yield() }
    #expect(await rig.screen.reads == 0, "no new Capture, no region selection")
    #expect(await rig.clipboard.writes == 0, "the clipboard is not touched")
    #expect(await rig.files.written.isEmpty, "nothing saved")
    #expect(await rig.trash.trashed.isEmpty)
    #expect(rig.model.state == before)
    #expect(rig.controller.isOpen, "the thumbnail stays until its own timeout")
    #expect(!rig.model.isClosed)
}
