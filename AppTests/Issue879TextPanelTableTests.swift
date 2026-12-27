import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #879 WI-2 (EXT-06 T10, P7-01, P7-12; ledger EXT-05, EXT-06): the recognised-text panel gains 按表格重新识别
// (state 38 `capture-thumbnail.html?kind=text&panel=1`: 「可以修改后再拷贝」, 按表格重新识别, 拷贝; state 40
// `table-entries.html?entry=panel`: it uses the original image). The Capture helper's panel hands its run's own image
// to the table request (#878's hand-off); the viewer's panel runs the viewer's Recognise Table on the image shown.
// Neither changes the recognised text or the clipboard until the user copies a table.

private let limit879 = Duration.seconds(5)

@MainActor private func eventually879(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit879
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private func catalogue879(_ key: String, _ language: String) throws -> String {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Resources/Localizable.xcstrings")
    let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let strings = try #require(root["strings"] as? [String: Any])
    let entry = try #require(strings[key] as? [String: Any], "missing catalogue key \(key)")
    let localizations = try #require(entry["localizations"] as? [String: Any])
    let localized = try #require(localizations[language] as? [String: Any], "\(key) has no \(language)")
    let unit = try #require(localized["stringUnit"] as? [String: Any])
    return try #require(unit["value"] as? String)
}

private func snapshot879(_ board: NSPasteboard) -> [[String: Data]] {
    (board.pasteboardItems ?? []).map { item in
        Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } })
    }
}

private let visible879 = NSRect(x: 1440, y: -200, width: 1920, height: 1055)

// MARK: - The Capture helper's panel

/// What the fake recogniser answers next.
private actor Text879 {
    var text = "会议纪要 2026-11-13\n联系电话 021-5555 0123"
    func set(_ value: String) { text = value }
}

@MainActor private final class Capture879Rig {
    let board = NSPasteboard(name: .init("mado.test.879.\(UUID().uuidString)"))
    let presenter: CaptureRecogniseTextPresenter
    var sent: [(png: Data, frame: NSRect)] = []
    let source = Text879()

    init(wired: Bool = true) {
        _ = NSApplication.shared
        weak var weakSelf: Capture879Rig?
        let source = source
        presenter = CaptureRecogniseTextPresenter(
            recognise: { _ in
                let text = await source.text
                return TextRecognitionResult(text: text, characterCount: text.count, engine: .onDevice, isEmpty: text.isEmpty)
            },
            pasteboard: NativeTextPasteboard(board), scheduleDismiss: { _, _ in }, scheduleConfirmationReset: { _ in },
            announce: { _ in })
        weakSelf = self
        if wired { presenter.recogniseTable = { png, frame in weakSelf?.sent.append((png, frame)) } }
    }
    deinit { MainActor.assumeIsolated { presenter.dismiss(); presenter.panel.orderOut(nil); board.releaseGlobally() } }

    var notice: RecogniseTextNoticeView? { presenter.overlay.noticeView }
    var textPanel: RecogniseTextPanelView? { presenter.overlay.panelView }

    /// Recognises `png`, then opens the panel from the notice.
    func openPanel(_ png: Data) async throws -> RecogniseTextPanelView {
        await presenter.present(png: png, visibleFrame: visible879).value
        let notice = try #require(notice)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: presenter.panel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        notice.mouseDown(with: click)
        return try #require(textPanel)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue879CapturePanelShowsRecogniseAsTableBetweenHintAndCopy() async throws {
    let rig = Capture879Rig()
    let panel = try await rig.openPanel(Data("png-879-a".utf8))
    let button = panel.recogniseTableButton
    #expect(button.superview === panel)
    #expect(!button.isHidden)
    #expect(button.title == String(localized: "Recognise as Table"))
    #expect(try catalogue879("Recognise as Table", "zh-Hans") == "按表格重新识别", "state 38 / 40 wording")
    #expect(try catalogue879("Recognise as Table", "en") == "Recognise as Table", "spec #866 / grilling decision 2")
    #expect(button.accessibilityIdentifier() == "recognise-text.recognise-table")
    // State 38 .foot: flex, gap 8; .btn height 26; 拷贝 is the trailing primary button.
    #expect(button.frame.height == 26)
    #expect(button.frame.minY == panel.copyButton.frame.minY)
    #expect(panel.copyButton.frame.minX - button.frame.maxX == 8)
    #expect(panel.copyButton.frame.maxX == panel.frame.width - 12)
    #expect(panel.footerLabel.frame.maxX <= button.frame.minX - 8)
    #expect(!panel.footerLabel.frame.intersects(button.frame))
    #expect(button.isEnabled)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue879CapturePanelRecogniseAsTableSendsTheRunImageAndKeepsTextAndClipboard() async throws {
    let rig = Capture879Rig()
    let png = Data("png-879-b".utf8)
    let panel = try await rig.openPanel(png)
    panel.textView.string = "edited 会议纪要"
    panel.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.textView))
    let board = snapshot879(rig.board)
    let changeCount = rig.board.changeCount
    panel.recogniseTableButton.performClick(nil)
    #expect(rig.sent.count == 1)
    #expect(rig.sent.first?.png == png, "the run's original image, not the recognised text")
    #expect(rig.sent.first?.frame == visible879)
    #expect(rig.textPanel === panel, "the text panel stays open")
    #expect(panel.textView.string == "edited 会议纪要", "the text result is not changed")
    #expect(rig.board.changeCount == changeCount, "the clipboard is not touched")
    #expect(snapshot879(rig.board) == board)
    panel.recogniseTableButton.performClick(nil)
    #expect(rig.sent.count == 2, "it can be chosen again while the panel shows")
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue879CapturePresenterKeepsTheImageOnlyWhileItsResultCanOpen() async throws {
    let rig = Capture879Rig()
    let png = Data("png-879-c".utf8)
    _ = try await rig.openPanel(png)
    #expect(rig.presenter.tableImage == png)
    rig.presenter.dismiss()
    #expect(rig.presenter.tableImage == nil, "a new Capture, selection or quit drops it")
    await rig.source.set("   ")
    await rig.presenter.present(png: png, visibleFrame: visible879).value
    #expect(rig.notice != nil)
    #expect(rig.presenter.tableImage == nil, "no text: there is no panel to recognise from")
    await rig.source.set("words")
    _ = try await rig.openPanel(png)
    rig.textPanel?.closeButton.performClick(nil)
    #expect(rig.textPanel == nil)
    #expect(rig.presenter.tableImage == nil, "closing the panel drops it")
    let unwired = Capture879Rig(wired: false)
    let plain = try await unwired.openPanel(png)
    #expect(plain.recogniseTableButton.superview == nil || plain.recogniseTableButton.isHidden,
            "no table hand-off: no button")
    #expect(unwired.presenter.tableImage == nil)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue879PanelFooterFitsInEnglishWideAndNarrow() throws {
    _ = NSApplication.shared
    for width in [CGFloat(800), 238] {
        let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        overlay.showPanel(text: "text", engine: "On-device Recognition", onEdit: nil, onCopy: nil, onClose: nil,
                          onRecogniseTable: {})
        let panel = try #require(overlay.panelView)
        panel.footerLabel.stringValue = "You can edit before copying again"
        panel.recogniseTableButton.title = "Recognise as Table"
        panel.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        let bounds = NSRect(origin: .zero, size: panel.frame.size)
        let button = panel.recogniseTableButton
        #expect(!button.isHidden)
        #expect(bounds.contains(button.frame), "width \(width): \(button.frame)")
        #expect(bounds.contains(panel.footerLabel.frame))
        #expect(!button.frame.intersects(panel.copyButton.frame))
        #expect(!panel.footerLabel.frame.intersects(button.frame), "width \(width)")
        #expect(!panel.footerLabel.frame.intersects(panel.copyButton.frame))
        #expect(!panel.footerLabel.frame.intersects(panel.scrollView.frame))
        #expect(!button.frame.intersects(panel.scrollView.frame))
        #expect((panel.footerLabel.cell?.cellSize(forBounds: panel.footerLabel.bounds).height ?? 100)
                <= panel.footerLabel.frame.height + 0.5, "the hint is not cut")
        #expect(button.frame.width >= min(ceil(button.intrinsicContentSize.width),
                                          bounds.width - 24 - panel.copyButton.frame.width - 8),
                "the name fits, or takes all the room left of 拷贝 when the panel is at its narrowest")
    }
}

// MARK: - The viewer's panel

private actor Settings879: TableRecognitionSettings {
    var current: TableRecognitionOptions
    init(_ options: TableRecognitionOptions) { current = options }
    func options() async -> TableRecognitionOptions { current }
    /// The consent answer is stored per host, as the App's preferences do; the flow reads it back before it sends.
    func grant(_ host: String) {
        current = TableRecognitionOptions(cloudEnabled: current.cloudEnabled, endpoint: current.endpoint,
                                          consent: TableRecognitionConsentRecord(host: host, granted: true))
    }
}

private actor Keys879: TableRecognitionCredentialStore {
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? { "sk-test-0879" }
}

private actor Transport879: HTTPTransport {
    private(set) var count = 0
    private var gated: Bool
    private var gate: CheckedContinuation<Void, Never>?
    let failure: URLError?
    let reply: HTTPResponse
    init(gated: Bool = false, failure: URLError? = nil) {
        self.gated = gated
        self.failure = failure
        let body = try! JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "message": ["role": "assistant", "content": "| 名称 | 数量 |\n|---|---|\n| 甲 | 1 |"],
            "finish_reason": "stop"]]])
        reply = HTTPResponse(statusCode: 200, body: body)
    }
    var waiting: Bool { gate != nil }
    func open() { gated = false; gate?.resume(); gate = nil }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        count += 1
        if gated { await withCheckedContinuation { gate = $0 } }
        try Task.checkCancellation()
        if let failure { throw failure }
        return reply
    }
    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        if failure == nil { onLoad() }
        return try await send(request, to: destination)
    }
}

@MainActor private final class Motion879: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

/// A viewer with a shown image, its text panel open on recognised text, and Recognise Table wired to fakes.
@MainActor private final class Viewer879Rig {
    let controller: CanvasWindowController
    let window: NSWindow
    let board = NSPasteboard(name: .init("mado.issue879.viewer.\(UUID().uuidString)"))
    let transport: Transport879
    var consentAnswer: Bool
    var consents = 0
    var notices: [NSAlert] = []
    var cancelWorking: (@MainActor () -> Void)?
    var table: ViewerRecogniseTableAdapter { controller.recogniseTableAdapter }

    init(transport: Transport879 = Transport879(), consentAnswer: Bool = true) throws {
        _ = NSApplication.shared
        self.transport = transport
        self.consentAnswer = consentAnswer
        let unavailable = Task<AccessServices, Error> { throw CancellationError() }
        controller = CanvasWindowController(pipeline: ImageIOPipeline(),
            preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
            motionPolicy: MotionPolicy(source: Motion879()))
        window = try #require(controller.window)
        board.clearContents()
        board.setString("before", forType: .string)
        let settings = Settings879(TableRecognitionOptions(cloudEnabled: true, endpoint: .deepSeek, consent: nil))
        controller.recogniseTextAdapter.pasteboard = board
        controller.recogniseTextAdapter.recognise = { _, _ in
            TextRecognitionResult(text: "名称 数量\n甲 1", characterCount: 7, engine: .onDevice, isEmpty: false)
        }
        table.pasteboard = board
        table.makeFlow = { clipboard, onChange in
            RecogniseTableFlow(settings: settings, credentials: Keys879(), transport: transport, clipboard: clipboard,
                               recordConsent: { host in await settings.grant(host) }, report: { _ in },
                               onChange: onChange)
        }
        table.presentConsent = { [weak self] _, _, answer in guard let self else { return }; consents += 1; answer(self.consentAnswer) }
        table.presentWorking = { [weak self] _, _, onCancel in guard let self else { return }; cancelWorking = onCancel }
        table.dismissWorking = { _, _ in }
        table.presentFailure = { [weak self] _, alert, _ in guard let self else { return }; notices.append(alert) }
        table.presentGuide = { [weak self] _, alert, _ in guard let self else { return }; notices.append(alert) }
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 24,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        controller.installImage(DecodedImage(image: try #require(context.makeImage()),
                                             sourcePixelSize: CGSize(width: 6, height: 4)),
                                fileURL: URL(fileURLWithPath: "/tmp/表格截图-879.png"))
    }

    func close() {
        table.panel?.close()
        window.close()
        board.releaseGlobally()
    }

    var overlay: RecogniseTextOverlay? { window.contentView?.subviews.compactMap { $0 as? RecogniseTextOverlay }.first }

    func openTextPanel() async throws -> RecogniseTextPanelView {
        controller.recogniseText()
        #expect(await eventually879 { controller.recogniseTextAdapter.model?.isRunning == false
                && overlay?.noticeView != nil })
        let notice = try #require(overlay?.noticeView)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        notice.mouseDown(with: click)
        return try #require(overlay?.panelView)
    }

    func settle() async {
        var seen: Task<Void, Never>?
        while let task = table.runTask, task != seen {
            seen = task
            await task.value
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue879ViewerPanelOffersRecogniseAsTableInTheTabOrder() async throws {
    let rig = try Viewer879Rig()
    defer { rig.close() }
    let panel = try await rig.openTextPanel()
    #expect(!panel.recogniseTableButton.isHidden)
    #expect(panel.recogniseTableButton.superview === panel)
    #expect(rig.controller.recogniseTextAdapter.panelKeyViews
            == [panel.textView, panel.recogniseTableButton, panel.copyButton, panel.closeButton] as [NSView],
            "editor, 按表格重新识别, 拷贝, 关闭: the footer's reading order")
}

/// AC 2: across start, cancel, failure and success the text result and the clipboard stay as they were; only Copy Table
/// writes the clipboard.
@MainActor @Test(.timeLimit(.minutes(3)))
func issue879ViewerPanelRecogniseAsTableRunsTheFlowAndLeavesTextAndClipboard() async throws {
    enum Ending: CaseIterable { case cancelConsent, cancelWorking, failure, success }
    for ending in Ending.allCases {
        let transport = switch ending {
        case .cancelWorking: Transport879(gated: true)
        case .failure: Transport879(failure: URLError(.notConnectedToInternet))
        default: Transport879()
        }
        let rig = try Viewer879Rig(transport: transport, consentAnswer: ending != .cancelConsent)
        defer { rig.close() }
        let panel = try await rig.openTextPanel()
        let text = panel.textView.string
        let board = snapshot879(rig.board)
        let changeCount = rig.board.changeCount
        let unchanged: @MainActor (String) -> Void = { moment in
            #expect(rig.overlay?.panelView === panel, "\(ending) \(moment): the text panel stays")
            #expect(panel.textView.string == text, "\(ending) \(moment): the text result is unchanged")
            #expect(rig.board.changeCount == changeCount, "\(ending) \(moment): the clipboard is unchanged")
            #expect(snapshot879(rig.board) == board, "\(ending) \(moment)")
        }
        panel.recogniseTableButton.performClick(nil)
        #expect(rig.table.flow != nil, "\(ending): the click started Recognise Table")
        unchanged("start")
        if ending == .cancelWorking {
            #expect(await eventually879 { rig.cancelWorking != nil })
            #expect(await eventuallyAsync879 { await transport.waiting })
            rig.cancelWorking?()
            await transport.open()
        }
        await rig.settle()
        #expect(rig.consents == 1, "\(ending): the consent sheet came first")
        switch ending {
        case .cancelConsent:
            #expect(await transport.count == 0, "declined: nothing sent")
        case .cancelWorking:
            #expect(rig.table.panel == nil)
        case .failure:
            #expect(await eventually879 { !rig.notices.isEmpty }, "the failure shows")
        case .success:
            #expect(await eventually879 { rig.table.panel != nil }, "the result panel shows")
        }
        unchanged("end")
        if ending == .success {
            rig.table.flow?.copyTable()
            #expect(rig.board.changeCount != changeCount, "Copy Table is what writes the clipboard")
            #expect(panel.textView.string == text)
        }
    }
}

@MainActor private func eventuallyAsync879(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit879
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
