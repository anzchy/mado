import AppKit
import CryptoKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #874 WI-2/WI-3: View › 识别表格… on the viewer's image (state 41 `consent`, `working`, `result`, `copied`;
// `design/prototypes/picsee-browser/states/table-flow.html`, manifest sha256 pinned below). The consent sheet names
// the real host; Cancel in the working sheet stops the request and never retries; the result panel shows the
// original image beside the table and copies only on Copy Table, as HTML and tab-separated text on one item.

@MainActor private final class Motion874: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

private actor Settings874: TableRecognitionSettings {
    var current: TableRecognitionOptions
    init(_ options: TableRecognitionOptions) { current = options }
    func set(_ options: TableRecognitionOptions) { current = options }
    func options() async -> TableRecognitionOptions { current }
}

private actor Keys874: TableRecognitionCredentialStore {
    let key: String?
    init(_ key: String?) { self.key = key }
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? { key }
}

private actor Transport874: HTTPTransport {
    private(set) var count = 0
    private(set) var requests: [URLRequest] = []
    private var gated: Bool
    private var gate: CheckedContinuation<Void, Never>?
    let reply: HTTPResponse
    let failure: URLError?
    let reportsLoad: Bool
    init(gated: Bool = false, content: String = "| 公司名称 | 主要产品 |\n|---|---|\n| Sensoror | MEMS <陀螺仪> |",
         status: Int = 200, finish: String = "stop", failure: URLError? = nil,
         reportsLoad: Bool? = nil) {
        self.gated = gated
        self.failure = failure
        self.reportsLoad = reportsLoad ?? (failure == nil)
        let body = try! JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "message": ["role": "assistant", "content": content], "finish_reason": finish]]])
        reply = HTTPResponse(statusCode: status, body: body)
    }
    var waiting: Bool { gate != nil }
    func open() { gated = false; gate?.resume(); gate = nil }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        count += 1
        requests.append(request)
        if gated { await withCheckedContinuation { gate = $0 } }
        try Task.checkCancellation()
        if let failure { throw failure }
        return reply
    }
    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        if reportsLoad { onLoad() }
        return try await send(request, to: destination)
    }
}

private actor LocalText876: OnDeviceTextRecognitionProviding {
    private(set) var calls = 0
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String {
        calls += 1
        return "local words"
    }
}

private let deepSeek874 = TableRecognitionEndpoint.deepSeek

private func options874(enabled: Bool = true, consent: Bool = false) -> TableRecognitionOptions {
    TableRecognitionOptions(cloudEnabled: enabled, endpoint: deepSeek874,
                            consent: consent ? TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true) : nil)
}

/// A viewer window with a shown image, its adapter wired to fakes, and every sheet recorded instead of shown.
@MainActor private final class Rig874App {
    let controller: CanvasWindowController
    let window: NSWindow
    let board = NSPasteboard(name: .init("mado.issue874.\(UUID().uuidString)"))
    let settings: Settings874
    let transport: Transport874
    var consentAlerts: [NSAlert] = []
    var consentAnswer = true
    var workingAlerts: [NSAlert] = []
    var dismissedWorking: [NSAlert] = []
    var cancelWorking: (@MainActor () -> Void)?
    var notices: [NSAlert] = []
    var adapter: ViewerRecogniseTableAdapter { controller.recogniseTableAdapter }

    init(options: TableRecognitionOptions = options874(), key: String? = "sk-test-0001",
         transport: Transport874 = Transport874()) throws {
        _ = NSApplication.shared
        let unavailable = Task<AccessServices, Error> { throw CancellationError() }
        controller = CanvasWindowController(pipeline: ImageIOPipeline(),
            preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
            motionPolicy: MotionPolicy(source: Motion874()))
        window = try #require(controller.window)
        let settings = Settings874(options)
        self.settings = settings
        self.transport = transport
        board.clearContents()
        board.setString("before", forType: .string)
        let adapter = controller.recogniseTableAdapter
        adapter.pasteboard = board
        adapter.makeFlow = { clipboard, onChange in
            RecogniseTableFlow(settings: settings, credentials: Keys874(key), transport: transport,
                clipboard: clipboard, recordConsent: { host in
                    let current = await settings.options()
                    await settings.set(TableRecognitionOptions(cloudEnabled: current.cloudEnabled,
                        endpoint: current.endpoint, consent: TableRecognitionConsentRecord(host: host, granted: true)))
                }, report: { _ in }, onChange: onChange)
        }
        adapter.presentConsent = { [weak self] _, alert, answer in
            guard let self else { return }
            consentAlerts.append(alert)
            answer(consentAnswer)
        }
        adapter.presentWorking = { [weak self] _, alert, onCancel in
            guard let self else { return }
            workingAlerts.append(alert)
            cancelWorking = onCancel
        }
        adapter.dismissWorking = { [weak self] _, alert in guard let self else { return }; dismissedWorking.append(alert) }
        adapter.presentFailure = { [weak self] _, alert, _ in guard let self else { return }; notices.append(alert) }
        // #877: setup needed and Cloud Recognition off have their own first-use dialogs; they count as notices here.
        adapter.presentGuide = { [weak self] _, alert, _ in guard let self else { return }; notices.append(alert) }
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 24,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let image = DecodedImage(image: try #require(context.makeImage()), sourcePixelSize: CGSize(width: 6, height: 4))
        controller.installImage(image, fileURL: URL(fileURLWithPath: "/tmp/表格截图.png"))
    }

    func close() {
        adapter.panel?.close()
        window.close()
        board.releaseGlobally()
    }

    func waitUntil(_ what: String, _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<600 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out waiting for \(what)")
    }

    /// Starts from the menu action and awaits every task the run hands on (the checks, then the request after
    /// the consent answer).
    func runToEnd() async throws {
        adapter.start()
        var seen: Task<Void, Never>?
        while let task = adapter.runTask, task != seen {
            seen = task
            await task.value
        }
    }
}

private func catalogue874(_ key: String, _ language: String) throws -> String {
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

private func stateFile874() throws -> String {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("design/prototypes/picsee-browser/states/table-flow.html")
    let data = try Data(contentsOf: file)
    // manifest.json `table-flow` sha256: the parity rows below are read against this exact page.
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #expect(digest == "897cf6c2a7c89977c8418b7c7f5b054550b0691e9366acb3dfe0cfbb1c8b99b3")
    return String(decoding: data, as: UTF8.self)
}

// MARK: - Menu

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874ViewMenuOffersRecogniseTableAfterRecogniseTextWithEllipsisAndNoShortcut() throws {
    _ = NSApplication.shared
    let previousMenu = NSApp.mainMenu
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: Motion874()))
    let window = try #require(controller.window)
    defer { window.close(); NSApp.mainMenu = previousMenu }
    let menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(),
        openWithoutWindow: {}, openSettings: {}, openDiagnostics: {}, windowController: { controller })
    defer { withExtendedLifetime(menu) {} }
    let view = try #require(NSApp.mainMenu?.items.first { $0.title == String(localized: "View") }?.submenu)
    let text = try #require(view.items.firstIndex { $0.accessibilityIdentifier() == "viewer.recognise-text.menu" })
    let index = try #require(view.items.firstIndex { $0.accessibilityIdentifier() == "viewer.recognise-table.menu" })
    #expect(index == text + 1, "识别表格 sits next to 识别文字 (spec #866 story 32)")
    let item = view.items[index]
    #expect(item.title == String(localized: "Recognise Table…"))
    #expect(item.title.hasSuffix("…"))
    #expect(item.keyEquivalent.isEmpty, "no shortcut until T9")
    #expect(!menu.validateMenuItem(item), "no image shown: unavailable")
    let context = try #require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    controller.installImage(DecodedImage(image: try #require(context.makeImage()), sourcePixelSize: CGSize(width: 3, height: 2)),
                            fileURL: URL(fileURLWithPath: "/tmp/table.png"))
    #expect(menu.validateMenuItem(item))
}

// MARK: - Clipboard

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874TablePasteboardWritesHTMLAndTabSeparatedTextOnOneItem() throws {
    let board = NSPasteboard(name: .init("mado.issue874.board.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("before", forType: .string)
    let table = RecognisedTable(rows: [["公司名称", "主要产品"], ["Sensonor", "MEMS <陀螺仪>"]])
    let payload = try TableClipboardPayload.build(from: table)
    #expect(NativeTablePasteboard(board).writeTable(html: payload.html, tabSeparated: payload.tabSeparated))
    #expect(board.pasteboardItems?.count == 1)
    let item = try #require(board.pasteboardItems?.first)
    #expect(item.types.contains(.html) && item.types.contains(.string))
    #expect(item.string(forType: .html) == payload.html)
    #expect(item.string(forType: .string) == "公司名称\t主要产品\nSensonor\tMEMS <陀螺仪>")
    #expect(payload.html.contains("<table border=\"1\">"))
}

// MARK: - Flow through the menu action

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874ConsentNamesTheHostThenTheResultPanelOpensWithoutCopying() async throws {
    let rig = try Rig874App()
    defer { rig.close() }
    #expect(rig.adapter.canStart)
    try await rig.runToEnd()
    let consent = try #require(rig.consentAlerts.first)
    #expect(rig.consentAlerts.count == 1)
    #expect(consent.messageText == String(format: String(localized: "Send this image to %@ to recognise the table?"),
                                          "api.deepseek.com"))
    #expect(consent.messageText.contains("api.deepseek.com"))
    #expect(consent.buttons.map(\.title) == [String(localized: "Agree and Recognise"), String(localized: "Cancel")])
    #expect(rig.workingAlerts.count == 1)
    #expect(rig.dismissedWorking.count == 1, "the working sheet ends when the result is in")
    let panel = try #require(rig.adapter.panel)
    #expect(panel.isVisible)
    #expect(panel.statusLabel.stringValue
        == "Table recognised · 2 rows, 2 columns (including header) · DeepSeek")
    let shown = panel.cells.joined().map(\.string)
    #expect(shown.contains("Sensoror"))
    #expect(shown.contains("MEMS <陀螺仪>"), "cell text is shown as text, never as markup")
    #expect(panel.sourceImageView.image != nil, "the original image is beside the table")
    #expect(rig.board.string(forType: .string) == "before", "no auto-copy")
    #expect(panel.copiedLabel.isHidden, "「表格已拷贝」 only after Copy Table")
    #expect(await rig.transport.count == 1)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874DecliningConsentSendsNothingAndOpensNothing() async throws {
    let rig = try Rig874App()
    defer { rig.close() }
    rig.consentAnswer = false
    try await rig.runToEnd()
    #expect(rig.consentAlerts.count == 1)
    #expect(await rig.transport.count == 0)
    #expect(await rig.settings.options().consent == nil, "declining records nothing")
    #expect(rig.workingAlerts.isEmpty && rig.notices.isEmpty)
    #expect(rig.adapter.panel == nil)
    #expect(rig.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874SwitchOffOrNoKeySendsNothingAndSaysSo() async throws {
    let off = try Rig874App(options: options874(enabled: false, consent: true))
    defer { off.close() }
    try await off.runToEnd()
    #expect(await off.transport.count == 0)
    #expect(off.consentAlerts.isEmpty && off.workingAlerts.isEmpty && off.adapter.panel == nil)
    #expect(off.notices.count == 1)
    #expect(off.notices.first?.messageText == String(localized: "Cloud Recognition is off"))

    let unset = try Rig874App(options: options874(consent: true), key: nil)
    defer { unset.close() }
    try await unset.runToEnd()
    #expect(await unset.transport.count == 0)
    #expect(unset.notices.first?.messageText == String(localized: "Connect a recognition service first"))
    #expect(unset.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874CancelInTheWorkingSheetStopsTheRequestWithoutRetryOrClipboardChange() async throws {
    let transport = Transport874(gated: true)
    let rig = try Rig874App(options: options874(consent: true), transport: transport)
    defer { rig.close() }
    rig.adapter.start()
    try await rig.waitUntil("the request is with the service") { await transport.waiting }
    let working = try #require(rig.workingAlerts.first)
    #expect(working.messageText == String(localized: "Recognising table…"))
    // #874 fix1 WI-2: the "was sent" line is the sheet's own label, filled in once the request is with the service.
    #expect(ViewerRecogniseTableAdapter.sentLine(of: working)?.stringValue.contains("api.deepseek.com") == true)
    #expect(working.buttons.map(\.title) == [String(localized: "Cancel")])
    let cancel = try #require(rig.cancelWorking)
    cancel()
    #expect(rig.adapter.flow?.state == .cancelled)
    #expect(rig.dismissedWorking.count == 1)
    await transport.open()
    await rig.adapter.runTask?.value
    try await Task.sleep(for: .milliseconds(100))
    #expect(await transport.count == 1, "never retried")
    #expect(rig.adapter.panel == nil)
    #expect(rig.notices.isEmpty, "a cancel is not a failure")
    #expect(rig.board.string(forType: .string) == "before")
    #expect(rig.adapter.canStart, "a new run can start after Cancel")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874CopyTableWritesOnceAndOnlyThenSaysTableCopiedAndThePanelStays() async throws {
    let rig = try Rig874App(options: options874(consent: true))
    defer { rig.close() }
    try await rig.runToEnd()
    let panel = try #require(rig.adapter.panel)
    #expect(panel.copyButton.title == String(localized: "Copy Table"))
    #expect(panel.copyButton.keyEquivalent == "\r", "Copy Table is the main button")
    panel.copyButton.performClick(nil)
    let item = try #require(rig.board.pasteboardItems?.first)
    #expect(rig.board.pasteboardItems?.count == 1)
    #expect(item.string(forType: .string) == "公司名称\t主要产品\nSensoror\tMEMS <陀螺仪>")
    let html = try #require(item.string(forType: .html))
    #expect(html.contains("<table border=\"1\">") && html.contains("MEMS &lt;陀螺仪&gt;"))
    #expect(!panel.copiedLabel.isHidden)
    #expect(panel.copiedLabel.stringValue == String(localized: "Table copied"))
    try await Task.sleep(for: .milliseconds(300))
    #expect(panel.isVisible && !panel.copiedLabel.isHidden, "no auto-dismiss")
}

// MARK: - Panel: resizable, keyboard, layout from state 41

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874PanelIsResizableAndKeepsTheState41LayoutAtAnySize() async throws {
    let rig = try Rig874App(options: options874(consent: true))
    defer { rig.close() }
    try await rig.runToEnd()
    let panel = try #require(rig.adapter.panel)
    #expect(panel.styleMask.contains(.resizable) && panel.styleMask.contains(.titled))
    #expect(panel.contentMinSize == RecognisedTablePanel.minimumContentSize)
    #expect(panel.title == String(localized: "Recognise Table"))
    // AppKit keeps a window inside its screen's visible frame, so a request taller than the
    // display comes back shorter (hosted CI at 1024 × 768: 1080 × 660 became 1080 × 642). The
    // expected size is the request as AppKit constrains it to the panel's screen, and the
    // layout must hold at whatever size the panel actually takes. The last request is taller
    // than any screen, so the constrained path runs on every machine, not only on CI.
    let screen = try #require(panel.screen ?? NSScreen.main)
    let sizes = [RecognisedTablePanel.defaultContentSize, RecognisedTablePanel.minimumContentSize,
                 NSSize(width: 1400, height: 900), NSSize(width: 1000, height: screen.frame.height + 400)]
    var taken: [NSSize] = []
    for size in sizes {
        panel.setContentSize(size)
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        taken.append(content.bounds.size)
        // Alignment rects: a push button's frame includes its bezel shadow; layout places the alignment rect.
        func frame(_ view: NSView) -> NSRect {
            let superview = view.superview ?? content
            return superview.convert(view.alignmentRect(forFrame: view.frame), to: content)
        }
        let got = content.bounds.size
        let asked = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        let expected = panel.contentRect(forFrameRect: panel.constrainFrameRect(asked, to: screen)).size
        #expect(got == expected, "asked \(size), screen \(screen.visibleFrame.size)")
        #expect(got.width >= panel.contentMinSize.width && got.height >= panel.contentMinSize.height)
        // `.panel .body { grid-template-columns: 230px 1fr }`; the table takes the rest.
        #expect(abs(frame(panel.sourceColumn).width - RecognisedTablePanel.sourceColumnWidth) < 0.5)
        #expect(frame(panel.tableScroll).minX >= frame(panel.sourceColumn).maxX - 0.5)
        #expect(frame(panel.tableScroll).width > 200)
        // Footer: padding 10 × 16, Copy Table then Close at the trailing edge, nothing cut off.
        let close = frame(panel.closeButton), copy = frame(panel.copyButton)
        #expect(abs(content.bounds.maxX - close.maxX - 16) < 0.5)
        #expect(copy.maxX <= close.minX - 8 + 0.5)
        #expect(close.minY >= 10 - 0.5 && copy.minY >= 10 - 0.5)
        #expect(frame(panel.footerNote).maxX <= copy.minX + 0.5)
        #expect(frame(panel.tableScroll).minY >= close.maxY, "the table never runs under the footer")
        // Header: the status line under the title bar, 16 pt in.
        #expect(abs(frame(panel.statusLabel).minX - 16) < 0.5)
        #expect(frame(panel.statusLabel).maxY <= content.bounds.maxY + 0.5)
        #expect(frame(panel.hintLabel).maxY <= frame(panel.statusLabel).minY + 0.5)
        #expect(frame(panel.tableScroll).maxY <= frame(panel.hintLabel).minY + 0.5)
    }
    // Resizable in fact, not only in the style mask: the large request grows the panel past the
    // minimum, and the too-tall one is kept on the screen.
    #expect(taken[2].width > taken[1].width && taken[2].height >= taken[1].height)
    #expect(taken[3].height < sizes[3].height && taken[3].height <= screen.visibleFrame.height)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874PanelIsKeyboardOperableAndReturnsFocusOnClose() async throws {
    let rig = try Rig874App(options: options874(consent: true))
    defer { rig.close() }
    try await rig.runToEnd()
    let panel = try #require(rig.adapter.panel)
    #expect(panel.initialFirstResponder === panel.copyButton)
    #expect(panel.copyButton.nextKeyView === panel.closeButton)
    // #875: Close is followed by More, Undo and the editable cells; the last cell goes back to Copy Table.
    #expect(panel.closeButton.nextKeyView === panel.moreButton)
    #expect(panel.cells.last?.last?.nextKeyView === panel.copyButton)
    #expect(panel.closeButton.title == String(localized: "Close"))
    #expect(panel.closeButton.keyEquivalent == "\u{1b}", "Esc closes the panel")
    panel.closeButton.performClick(nil)
    #expect(!panel.isVisible)
    #expect(rig.adapter.panel == nil)
    #expect(rig.adapter.flow?.state == .idle)
    #expect(rig.window.firstResponder === rig.controller.canvas, "focus goes back to the image")
    #expect(rig.board.string(forType: .string) == "before")
}

// MARK: - Words: English and Simplified Chinese, as state 41 writes them

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876TextOnlyRunsOnlyAfterItsOwnFailureButtonIsClicked() async throws {
    let rig = try Rig874App(options: options874(consent: true),
                            transport: Transport874(content: "no table"))
    defer { rig.close() }
    var failure: (NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)?
    var localRuns = 0
    rig.adapter.presentFailure = { _, alert, answer in failure = (alert, answer) }
    rig.adapter.recogniseTextOnly = { _ in localRuns += 1 }
    rig.adapter.selectAgain = {}
    try await rig.runToEnd()
    #expect(rig.adapter.flow?.state == .failed(.noTable))
    #expect(localRuns == 0)
    #expect(rig.board.string(forType: .string) == "before")
    let shown = try #require(failure)
    #expect(shown.0.buttons.map(\.title) == ["Select Again", "Retry", "Recognise Text Only (On-device)", "Cancel"])
    shown.1(.alertThirdButtonReturn)
    #expect(localRuns == 1)
    #expect(rig.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876Fix1TextOnlyUsesLocalServiceAndNoCloudTransport() async throws {
    let transport = Transport874(content: "no table")
    let rig = try Rig874App(options: options874(consent: true), transport: transport)
    defer { rig.close() }
    let local = LocalText876()
    let textAdapter = rig.controller.recogniseTextAdapter
    textAdapter.pasteboard = rig.board
    textAdapter.makeOnDeviceService = { TextRecognitionService(onDevice: local) }
    var failure: (NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)?
    rig.adapter.presentFailure = { _, alert, answer in failure = (alert, answer) }
    try await rig.runToEnd()
    #expect(await transport.count == 1)
    #expect(await local.calls == 0)
    #expect(rig.board.string(forType: .string) == "before")
    let shown = try #require(failure)
    let index = try #require(shown.0.buttons.firstIndex { $0.title == "Recognise Text Only (On-device)" })
    shown.1(NSApplication.ModalResponse(rawValue:
        NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
    let task = try #require(textAdapter.recognitionTask)
    await task.value
    #expect(await local.calls == 1)
    #expect(textAdapter.model?.notice == .copied(count: 11, engine: .onDevice))
    #expect(rig.board.string(forType: .string) == "local words")
    #expect(await transport.count == 1, "Text Only did not use the table cloud transport")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876ViewerCannotOfferSelectAgainBeforeCaptureEntryExists() async throws {
    let rig = try Rig874App(options: options874(consent: true),
                            transport: Transport874(content: "no table"))
    defer { rig.close() }
    var shown: NSAlert?
    rig.adapter.presentFailure = { _, alert, _ in shown = alert }
    try await rig.runToEnd()
    let button = try #require(shown?.buttons.first)
    #expect(button.title == "Select Again (Coming Soon)")
    #expect(!button.isEnabled)
    #expect(button.accessibilityLabel() == "Select Again, Coming Soon")
    #expect(button.keyEquivalent == "")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876Fix1EveryFailureHasANeutralCancelThatDoesNothing() async throws {
    let cases: [(RecogniseTableState, Transport874)] = [
        (.failed(.keyRejected), Transport874(status: 401)),
        (.failed(.noTable), Transport874(content: "no table")),
        (.failed(.incomplete), Transport874(finish: "length")),
        (.failed(.offline), Transport874(failure: URLError(.notConnectedToInternet))),
        (.notSent(.imageTooLarge), Transport874()),
    ]
    for (expected, transport) in cases {
        let rig = try Rig874App(options: options874(consent: true), transport: transport)
        defer { rig.close() }
        if expected == .notSent(.imageTooLarge) {
            let context = try #require(CGContext(data: nil, width: 8193, height: 4, bitsPerComponent: 8,
                bytesPerRow: 8193 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let image = try #require(context.makeImage())
            rig.controller.installImage(DecodedImage(image: image,
                sourcePixelSize: CGSize(width: 8193, height: 4)),
                fileURL: URL(fileURLWithPath: "/tmp/table-too-wide.png"))
        }
        var failure: (NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)?
        rig.adapter.presentFailure = { _, alert, answer in failure = (alert, answer) }
        try await rig.runToEnd()
        #expect(rig.adapter.flow?.state == expected)
        let shown = try #require(failure)
        let cancel = try #require(shown.0.buttons.last)
        #expect(cancel.title == String(localized: "Cancel"))
        #expect(cancel.isEnabled)
        #expect(cancel.keyEquivalent == "\u{1b}")
        let beforeCount = await transport.count
        let beforeImage = try #require(rig.controller.canvas.backdropFrame.image)
        let response = NSApplication.ModalResponse(rawValue:
            NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + shown.0.buttons.count - 1)
        shown.1(response)
        #expect(await transport.count == beforeCount)
        #expect(rig.board.string(forType: .string) == "before")
        #expect(rig.controller.recogniseTextAdapter.model == nil)
        #expect(rig.controller.canvas.backdropFrame.image === beforeImage)
        #expect(rig.adapter.flow?.state == expected)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876Fix1OfflineWordsMatchWhetherTheTransportStarted() async throws {
    let cases: [(URLError.Code, Bool, String)] = [
        (.notConnectedToInternet, false, "Check your connection and retry. The image was not sent."),
        (.networkConnectionLost, true,
         "Check your connection and retry. If the connection dropped mid-send, the image may have been partly sent."),
    ]
    for (code, reportsLoad, expected) in cases {
        let transport = Transport874(failure: URLError(code), reportsLoad: reportsLoad)
        let rig = try Rig874App(options: options874(consent: true), transport: transport)
        defer { rig.close() }
        var failure: NSAlert?
        rig.adapter.presentFailure = { _, alert, _ in failure = alert }
        try await rig.runToEnd()
        let alert = try #require(failure)
        #expect(alert.messageText == "Can't connect to the internet")
        #expect(alert.informativeText == expected)
        #expect(await transport.count == 1)
        #expect(rig.board.string(forType: .string) == "before")
    }
    #expect(try catalogue874("Check your connection and retry. If the connection dropped mid-send, the image may have been partly sent.", "zh-Hans")
        == "请检查网络后重试。网络中断时图片可能已经部分发送。")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876Fix1RetryStartsANewRequestAndChecksConsentAgain() async throws {
    let transport = Transport874(content: "no table")
    let rig = try Rig874App(options: options874(consent: true), transport: transport)
    defer { rig.close() }
    var failure: (NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)?
    rig.adapter.presentFailure = { _, alert, answer in failure = (alert, answer) }
    let originalImage = try #require(rig.controller.canvas.backdropFrame.image)
    try await rig.runToEnd()
    #expect(rig.adapter.flow?.state == .failed(.noTable))
    #expect(await transport.count == 1)
    #expect(rig.consentAlerts.isEmpty)
    await rig.settings.set(options874(consent: false))
    let shown = try #require(failure)
    let retryIndex = try #require(shown.0.buttons.firstIndex { $0.title == "Retry" })
    shown.1(NSApplication.ModalResponse(rawValue:
        NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + retryIndex))
    var seen: Task<Void, Never>?
    while let task = rig.adapter.runTask, task != seen {
        seen = task
        await task.value
    }
    #expect(rig.consentAlerts.count == 1, "Retry re-checks consent for the host")
    #expect(await transport.count == 2, "Retry starts exactly one new request")
    #expect(rig.adapter.flow?.state == .failed(.noTable))
    #expect(rig.board.string(forType: .string) == "before")
    #expect(rig.controller.canvas.backdropFrame.image === originalImage)
    let requests = await transport.requests
    try #require(requests.count == 2)
    let first = try #require(imageBytes874(requests[0]))
    let second = try #require(imageBytes874(requests[1]))
    #expect(first == second, "Retry sends exactly the same source image bytes")
}

private func imageBytes874(_ request: URLRequest) -> Data? {
    guard let body = request.httpBody,
          let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let messages = object["messages"] as? [[String: Any]],
          let content = messages.first?["content"] as? [[String: Any]],
          let imageURL = content.first(where: { $0["type"] as? String == "image_url" })?["image_url"] as? [String: Any],
          let url = imageURL["url"] as? String, let comma = url.firstIndex(of: ",") else { return nil }
    return Data(base64Encoded: String(url[url.index(after: comma)...]))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876Fix1OpenSettingsFromKeyAndOfflineUsesTableGroup() async throws {
    let cases: [(Transport874, RecogniseTableState)] = [
        (Transport874(status: 401), .failed(.keyRejected)),
        (Transport874(failure: URLError(.notConnectedToInternet)), .failed(.offline)),
    ]
    for (transport, expected) in cases {
        let rig = try Rig874App(options: options874(consent: true), transport: transport)
        defer { rig.close() }
        var failure: (NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)?
        var opened: [TableRecognitionSetupStep] = []
        rig.adapter.presentFailure = { _, alert, answer in failure = (alert, answer) }
        rig.adapter.openSettings = { step in opened.append(step) }
        try await rig.runToEnd()
        #expect(rig.adapter.flow?.state == expected)
        let shown = try #require(failure)
        let index = try #require(shown.0.buttons.firstIndex { $0.title == "Open Settings" })
        let calls = await transport.count
        shown.1(NSApplication.ModalResponse(rawValue:
            NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
        #expect(opened == [.connectService])
        #expect(await transport.count == calls)
        #expect(rig.board.string(forType: .string) == "before")
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876ComingSoonLabelFitsBothLanguagesAndAppearances() throws {
    _ = NSApplication.shared
    for language in ["en", "zh-Hans"] {
        let shown = try catalogue874("Select Again (Coming Soon)", language)
        let voiceOver = try catalogue874("Select Again, Coming Soon", language)
        #expect(voiceOver.contains(language == "en" ? "Coming Soon" : "即将推出"))
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let button = NSButton(title: shown, target: nil, action: nil)
            button.appearance = try #require(NSAppearance(named: name))
            button.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            button.frame = NSRect(x: 0, y: 0, width: 220, height: 32)
            let textWidth = (shown as NSString).size(withAttributes: [.font: button.font!]).width
            expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                textWidth: textWidth, frame: button.frame.size), view: button, shown: shown,
                locale: "\(language)/\(name.rawValue)", test: "issue876ComingSoonLabelFits")
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876ReducedPreviewWithoutOriginalIsRefusedBeforeSending() async throws {
    let rig = try Rig874App(options: options874(consent: true))
    defer { rig.close() }
    rig.adapter.presentFailure = { _, _, _ in }
    let preview = try #require(rig.controller.canvas.backdropFrame.image)
    rig.controller.installImage(DecodedImage(image: preview,
        sourcePixelSize: CGSize(width: 8193, height: 4)),
        fileURL: URL(fileURLWithPath: "/tmp/table-preview-only.png"))
    try await rig.runToEnd()
    #expect(rig.adapter.flow?.state == .notSent(.unsupportedImage))
    #expect(await rig.transport.count == 0)
    #expect(rig.board.string(forType: .string) == "before")
    #expect(rig.controller.canvas.backdropFrame.image?.width == preview.width)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876FailureWordsFitBothLanguagesAndAppearancesAtMinimumContentWidth() throws {
    _ = NSApplication.shared
    let keys = [
        "The service doesn't accept this key", "Nothing was recognised or copied. Replace the key in Settings.",
        "Recognise Text Only uses this Mac and returns text, not a table. Click it separately to run.",
        "No table found", "The service found no table in this image. Select an area containing just one table.",
        "Incomplete result", "The service's reply was cut off. Rows or columns may be missing, so it was not treated as success. Select a long table in sections.",
        "Can't connect to the internet", "Check your connection and retry. The image was not sent.",
        "Check your connection and retry. If the connection dropped mid-send, the image may have been partly sent.",
        "This image is too large", "It exceeds the service's size limit and was not sent. Select a smaller area; split a dense or long table into sections.",
        "The image is never silently reduced: small text may become harder to read.",
        "Open Settings", "Retry", "Select Again", "Recognise Text Only (On-device)",
    ]
    for language in ["en", "zh-Hans"] {
      for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
        let appearance = try #require(NSAppearance(named: appearanceName))
        for key in keys {
            let shown = try catalogue874(key, language)
            let field = NSTextField(wrappingLabelWithString: shown)
            field.appearance = appearance
            field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            field.frame = NSRect(x: 0, y: 0, width: 320, height: 150)
            expectLayoutFits(layoutLabelMeasure(shown, font: field.font!, frame: field.frame.size), view: field,
                             shown: shown, locale: "\(language)/\(appearanceName.rawValue)", test: "issue876FailureWordsFit")
        }
      }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874EveryStringIsLocalisedAndTheChineseMatchesState41() throws {
    let page = try stateFile874()
    // (key, Chinese, how state 41 writes it, or nil when the page has no such text)
    let rows: [(String, String, String?)] = [
        ("Recognise Table…", "识别表格…", nil),
        ("Recognise Table", "识别表格", "aria-label=\"识别表格\""),
        ("Send this image to %@ to recognise the table?", "将这张图片发送到 %@ 识别表格？", "将这张图片发送到 ' + SERV + ' 识别表格？"),
        ("The image leaves your Mac, is processed by that service, and its privacy policy applies. You can turn off Cloud Recognition in Settings at any time.",
         "图片会离开你的 Mac，由该服务处理，并适用其隐私政策。你可以随时在设置中关闭云识别。",
         "图片会离开你的 Mac，由该服务处理，并适用其隐私政策。你可以随时在设置中关闭云识别。"),
        ("Consent covers only this server; a different address asks again.",
         "同意只对这个服务器有效；换了地址会再问一次。", "同意只对这个服务器有效；换了地址会再问一次。"),
        ("Agree and Recognise", "同意并识别", "同意并识别"),
        ("Recognising table…", "正在识别表格…", "正在识别表格…"),
        ("The image was sent to %@. This usually takes a few seconds to over ten seconds.",
         "图片已发送到 %@。通常几秒到十几秒。", "图片已发送到 ' + SERV + '。通常几秒到十几秒。"),
        ("Cancelling doesn't retry automatically; a request already sent may have been charged.",
         "取消后不会自动重试；已发送的请求可能已产生费用。", "取消后不会自动重试；已发送的请求可能已产生费用。"),
        ("Table recognised · %@, %@ (including header) · %@", "表格已识别 · 共 %@、%@（含表头） · %@", nil),
        ("Table recognised · %@, %@ · %@", "表格已识别 · 共 %@、%@ · %@", nil),
        ("%lld rows", "%lld 行", nil),
        ("%lld columns", "%lld 列", nil),
        ("Check the text and the rows and columns: click a cell to edit it.", "请核对文字与行列：点一个单元格可以直接修改。",
         "请核对文字与行列"),
        ("Original", "原图", "<small>原图</small>"),
        ("Pasted into Word it is a complete table; pasted as plain text it is tab-separated text.",
         "粘贴到 Word 是完整的表格；粘贴到纯文本是用制表符分隔的文字", "粘贴到 Word 是完整的表格；粘贴到纯文本是用制表符分隔的文字"),
        ("Copy Table", "拷贝表格", "拷贝表格"),
        ("Table copied", "表格已拷贝", "表格已拷贝"),
        ("Cloud Recognition is off", "云识别已关闭", "云识别已关闭"),
        ("Connect a recognition service first", "首次使用需要连接识别服务", "首次使用需要连接识别服务"),
        ("Couldn't recognise the table", "无法识别表格", nil),
        ("This image is too large", "这张图片太大", "这张图片太大"),
    ]
    for (key, chinese, onPage) in rows {
        #expect(try catalogue874(key, "en").isEmpty == false, "\(key) has English")
        #expect(try catalogue874(key, "zh-Hans") == chinese, "\(key)")
        if let onPage { #expect(page.contains(onPage), "state 41 writes \(onPage)") }
    }
    // The header count follows state 41's 「共 7 行、4 列（含表头）」.
    #expect(page.contains("共 7 行、4 列${HDR ? '（含表头）' : ''}"))
    #expect(try catalogue874("Close", "zh-Hans") == "关闭" && page.contains("B('关闭')"))
    #expect(try catalogue874("Cancel", "zh-Hans") == "取消" && page.contains("B('取消')"))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue874StatusLineCountsRowsAndColumnsAndNamesTheService() {
    let table = RecognisedTable(rows: Array(repeating: ["a", "b", "c", "d"], count: 7))
    #expect(RecognisedTablePanel.status(for: RecognisedTableResult(table: table, serviceName: "DeepSeek"))
        == "Table recognised · 7 rows, 4 columns (including header) · DeepSeek")
    let one = RecognisedTable(rows: [["only"]], firstRowIsHeader: false)
    #expect(RecognisedTablePanel.status(for: RecognisedTableResult(table: one, serviceName: "gw.example.com"))
        == "Table recognised · 1 row, 1 column · gw.example.com")
}
