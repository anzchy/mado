import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure

// #878 WI-3: 截图并识别表格 from the Capture Bar. The helper leaves a request in the App Group (ADR-0022) and Mado runs
// Recognise Table: a `setup` request checks setup before the region selection (T8, state 41 `setup` / `off`), an
// `image` request recognises the captured region through the viewer's flow (T5: consent, working, result, failures).
// Every sheet is recorded instead of shown, and the host window is never put on screen.

final class Store878: CaptureTableHandoffPort, @unchecked Sendable {
    var held: (request: CaptureTableRequest, image: Data?)?
    func write(_ request: CaptureTableRequest, image: Data?) -> Bool { held = (request, image); return true }
    func discard(nonce: UUID) { if held?.request.nonce == nonce { held = nil } }
    func sweep(now: Date) {}
    func take() -> (request: CaptureTableRequest, image: Data?)? { defer { held = nil }; return held }
}

actor Keys878: TableRecognitionCredentialStore {
    var key: String?
    init(_ key: String?) { self.key = key }
    func set(_ key: String?) { self.key = key }
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? { key }
}

/// The service's reply: the content a model sends back.
actor Transport878: HTTPTransport {
    private(set) var bodies: [Data] = []
    let content: String
    init(content: String = "| A | B |\n|---|---|\n| 1 | 2 |") { self.content = content }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        try await send(request, to: destination, onStart: {}, onLoad: {})
    }
    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void) async throws -> HTTPResponse {
        try await send(request, to: destination, onStart: onStart, onLoad: {})
    }
    func send(_ request: URLRequest, to destination: HTTPDestination, onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        onLoad()
        bodies.append(request.httpBody ?? Data())
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "message": ["role": "assistant", "content": content], "finish_reason": "stop"]]])
        return HTTPResponse(statusCode: 200, body: body)
    }
    /// The bytes of the data URL the request carried.
    func sentImage() -> Data? {
        guard let body = bodies.last,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = object["messages"] as? [[String: Any]],
              let parts = messages.first?["content"] as? [[String: Any]],
              let part = parts.first(where: { $0["type"] as? String == "image_url" }),
              let url = (part["image_url"] as? [String: Any])?["url"] as? String,
              let comma = url.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]))
    }
}

func png878() throws -> Data {
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try picture874F(8, 5), nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

@MainActor final class Rig878Run {
    let store = Store878()
    private(set) var lastSentRequestNonce: UUID?
    let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 1), styleMask: [.borderless],
                        backing: .buffered, defer: true)
    let receiver: CaptureTableReceiver
    let settings: Settings874F
    let keys: Keys878
    let transport: Transport878
    let board = NSPasteboard(name: .init("mado.issue878.\(UUID().uuidString)"))
    var posted: [String] = []
    var guides: [NSAlert] = []
    var answerGuide: (@MainActor (Bool) -> Void)?
    var opened: [TableRecognitionSetupStep] = []
    var consents: [NSAlert] = []
    var answerConsent: (@MainActor (Bool) -> Void)?
    var failures: [(NSAlert, @MainActor (NSApplication.ModalResponse) -> Void)] = []
    var hostShown = 0
    /// Calls of the result panel's activation (#967 fix1).
    var activations = 0
    /// The capture host's moments (#973): `remember` (the app in front noted), `show`, `return` (given back).
    var hostEvents: [String] = []
    /// Reports another app becoming active while the host watches (#973 fix1); nil while nothing watches.
    var activateOtherApp: (@MainActor (@escaping @MainActor () -> Void) -> Void)?
    var adapter: ViewerRecogniseTableAdapter { receiver.adapter }
    /// Reports Mado's own activation while the adapter watches for it after a give-back (#973 fix2 r1).
    var madoActivated: (@MainActor () -> Void)?
    var isWatchingMado: Bool { madoActivated != nil }
    /// The adapter's timers, run by the test (#973 fix2 r1).
    var timers: [(delay: TimeInterval, body: @MainActor () -> Void)] = []
    /// The adapter's public log lines (#973 fix2 r1).
    var frontLog: [String] = []

    init(enabled: Bool = true, key: String? = "sk-test-0001", consent: Bool = true, content: String? = nil) {
        _ = NSApplication.shared
        host.isReleasedWhenClosed = false
        let settings = Settings874F(TableRecognitionOptions(cloudEnabled: enabled, endpoint: .deepSeek,
            consent: consent ? TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true) : nil))
        let keys = Keys878(key)
        let transport = content.map(Transport878.init(content:)) ?? Transport878()
        self.settings = settings
        self.keys = keys
        self.transport = transport
        receiver = CaptureTableReceiver(store: store, host: host)
        receiver.setupStep = { await RecogniseTableFlow.setupStep(settings: settings, credentials: keys) }
        receiver.post = { [unowned self] in posted.append($0) }
        board.clearContents()
        board.setString("before", forType: .string)
        let adapter = receiver.adapter
        adapter.pasteboard = board
        adapter.showHost = { [unowned self] _ in hostShown += 1; hostEvents.append("show") }
        adapter.rememberFrontmostApp = { [unowned self] _ in
            hostEvents.append("remember")
            return { [unowned self] in hostEvents.append("return") }
        }
        adapter.watchFrontmostApps = { [unowned self] report in
            activateOtherApp = report
            return { [unowned self] in activateOtherApp = nil }
        }
        adapter.activateForResult = { [unowned self] in activations += 1 }
        adapter.madoActivations = { [unowned self] report in
            madoActivated = report
            return { [unowned self] in madoActivated = nil }
        }
        adapter.afterDelay = { [unowned self] delay, body in timers.append((delay, body)) }
        adapter.frontLog = { [unowned self] in frontLog.append($0) }
        adapter.makeFlow = { clipboard, onChange in
            RecogniseTableFlow(settings: settings, credentials: keys, transport: transport, clipboard: clipboard,
                recordConsent: { host in
                    let current = await settings.options()
                    await settings.set(TableRecognitionOptions(cloudEnabled: current.cloudEnabled,
                        endpoint: current.endpoint, consent: TableRecognitionConsentRecord(host: host, granted: true)))
                }, report: { _ in }, onChange: onChange)
        }
        adapter.presentGuide = { [unowned self] _, alert, answer in guides.append(alert); answerGuide = answer }
        adapter.dismissGuide = { _, _ in }
        adapter.openSettings = { [unowned self] in opened.append($0) }
        adapter.presentConsent = { [unowned self] _, alert, answer in consents.append(alert); answerConsent = answer }
        adapter.presentWorking = { _, _, _ in }
        adapter.dismissWorking = { _, _ in }
        adapter.dismissConsent = { _, _ in }
        adapter.presentFailure = { [unowned self] _, alert, answer in failures.append((alert, answer)) }
    }

    /// `frontApp` is the app the request names (#973 fix2 r1).
    func send(_ kind: CaptureTableRequest.Kind, image: Data? = nil, age: TimeInterval = 1,
              frontApp: CaptureTableRequest.FrontApp? = nil) async throws {
        let request = CaptureTableRequest(kind: kind, createdAt: Date().addingTimeInterval(-age), frontApp: frontApp)
        lastSentRequestNonce = request.nonce
        store.write(request, image: image)
        receiver.receive()
        try await settle()
    }

    func settle() async throws {
        await receiver.setupTask?.value
        var seen: Task<Void, Never>?
        while let task = adapter.runTask, task != seen {
            seen = task
            await task.value
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    func close() {
        adapter.panel?.close()
        host.close()
        board.releaseGlobally()
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878NothingConfiguredShowsSetupBeforeTheRegionSelection() async throws {
    let rig = Rig878Run(key: nil)
    defer { rig.close() }
    try await rig.send(.setup)
    // State 41 `setup` before any selection: the helper is not told to select, nothing is sent.
    #expect(rig.posted.isEmpty)
    let first = try #require(rig.guides.first)
    #expect(first.messageText == "Connect a recognition service first")
    #expect(first.buttons.map(\.title) == ["Set Up", "Cancel"])
    #expect(rig.hostShown >= 1)
    rig.answerGuide?(true)
    #expect(rig.opened == [.connectService])
    #expect(rig.guides.count == 2)
    #expect(rig.guides[1].buttons.map(\.title) == ["Continue Recognition", "Cancel"])
    #expect(rig.posted.isEmpty, "Set Up alone does not start a selection")
    // The key is saved in Settings; Continue Recognition checks again and only then asks for the selection.
    await rig.keys.set("sk-test-0001")
    rig.answerGuide?(true)
    try await rig.settle()
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification])
    #expect(await rig.transport.bodies.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878CloudOffShowsItsDialogAndCancelSelectsNothing() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.setup)
    let off = try #require(rig.guides.first)
    #expect(off.messageText == "Cloud Recognition is off")
    #expect(off.buttons.map(\.title) == ["Open Settings", "Cancel"])
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.posted.isEmpty)
    #expect(rig.opened.isEmpty)
    #expect(rig.guides.count == 1)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878ReadyGoesStraightToTheRegionSelectionAndStaleRequestsAreDropped() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    try await rig.send(.setup, age: 61)
    #expect(rig.posted.isEmpty, "a request older than a minute is dropped")
    try await rig.send(.setup)
    #expect(rig.guides.isEmpty)
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification])
    #expect(rig.hostShown == 0, "ready: Mado neither shows nor activates anything before the selection (fix1 WI-3)")
    try await rig.send(.image, image: nil)
    #expect(rig.adapter.flow == nil, "an image request without its image starts nothing")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878CapturedRegionGoesThroughConsentAndTheFlowAsItsOwnBytes() async throws {
    let rig = Rig878Run(consent: false)
    defer { rig.close() }
    let png = try png878()
    try await rig.send(.image, image: png)
    // T5: consent for the host first; nothing is sent before it.
    let consent = try #require(rig.consents.first)
    #expect(consent.messageText.contains("api.deepseek.com"))
    #expect(await rig.transport.bodies.isEmpty)
    #expect(rig.hostShown >= 1)
    rig.answerConsent?(true)
    try await rig.settle()
    #expect(await rig.transport.sentImage() == png, "the captured PNG goes as it is")
    let panel = try #require(rig.adapter.panel)
    #expect(rig.adapter.flow?.state.isResult == true)
    #expect(rig.board.string(forType: .string) == "before", "nothing copied before Copy Table")
    // Recognise Text Only in the result panel goes back to the helper's on-device recognition.
    #expect(panel.canRecogniseTextOnly())
    panel.onRecogniseTextOnly()
    #expect(rig.posted == [UserDefaultsCaptureTableTextOnlyClaim.notification(
        for: try #require(rig.lastSentRequestNonce))])
    #expect(rig.adapter.panel == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878FailureSelectAgainAndTextOnlyGoBackToTheHelper() async throws {
    let rig = Rig878Run(content: "no table")
    defer { rig.close() }
    try await rig.send(.image, image: try png878())
    #expect(rig.adapter.flow?.state == .failed(.noTable))
    let (alert, answer) = try #require(rig.failures.first)
    // Select Again is live on the capture path (it stays Coming Soon only without a selection to go back to).
    #expect(alert.buttons.map(\.title) == ["Select Again", "Retry", "Recognise Text Only (On-device)", "Cancel"])
    #expect(alert.buttons[0].isEnabled)
    answer(.alertFirstButtonReturn)
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification])
    #expect(rig.adapter.flow?.state == .idle, "the run is over once its sheet is answered")
    try await rig.send(.image, image: try png878())
    let second = try #require(rig.failures.last)
    second.1(.alertThirdButtonReturn)
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification,
                           UserDefaultsCaptureTableTextOnlyClaim.notification(
                            for: try #require(rig.lastSentRequestNonce))])
    #expect(rig.board.string(forType: .string) == "before")
}

@Test(.timeLimit(.minutes(3)))
func issue878HelperRoutesTheTableShortcutToMadoAndTheSelectionToTable() {
    #expect(CaptureHelperCommand.command(for: .recognizeTable) == .requestTable)
    #expect(CaptureSelectionOutcome.route(purpose: .recogniseTable, target: .fullScreen(displayID: 1))
            == .recogniseTable)
    #expect(CaptureSelectionOutcome.route(purpose: .recogniseText, target: .fullScreen(displayID: 1)) == .recognise)
    #expect(CaptureSelectionOutcome.route(purpose: .recogniseTable, target: nil) == .none)
}

private extension RecogniseTableState {
    var isResult: Bool { if case .result = self { true } else { false } }
}

/// Setup checks held until released, counted (#878 fix1 WI-4).
@MainActor private final class Gate878 {
    var calls = 0
    /// Open for good: later checks pass at once.
    var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        calls += 1
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func open() {
        let all = waiting
        waiting = []
        for continuation in all { continuation.resume() }
    }
}

// #878 fix1 WI-4 (gpt M1, opus L4): a second press while setup is still being checked starts no second check, so
// the helper is told to select exactly once.
@MainActor @Test(.timeLimit(.minutes(3)))
func issue878RapidRepeatedRequestsPostOneRegionSelection() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    let gate = Gate878()
    let settings = rig.settings, keys = rig.keys
    rig.receiver.setupStep = {
        await gate.wait()
        return await RecogniseTableFlow.setupStep(settings: settings, credentials: keys)
    }
    rig.store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
    rig.receiver.receive()
    for _ in 0..<2000 where gate.calls == 0 { await Task.yield() }
    #expect(gate.calls == 1)
    for _ in 0..<3 {
        rig.store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
        rig.receiver.receive()
    }
    for _ in 0..<200 { await Task.yield() }
    gate.open()
    try await rig.settle()
    for _ in 0..<200 { await Task.yield() }
    gate.open()
    try await rig.settle()
    #expect(gate.calls == 1, "one setup check at a time")
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification])
    #expect(rig.store.held == nil, "the dropped requests are used up")
    // Once that check is over, the next press checks again.
    gate.isOpen = true
    rig.store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
    rig.receiver.receive()
    for _ in 0..<2000 where gate.calls == 1 { await Task.yield() }
    try await rig.settle()
    #expect(rig.posted == [CaptureBarIdentity.tableSelectNotification, CaptureBarIdentity.tableSelectNotification])
}

// #878 fix1 WI-5 (opus M4): Mado logs every request it drops, by kind and reason only.
@MainActor @Test(.timeLimit(.minutes(3)))
func issue878ReceiverLogsEachDroppedRequestByKindOnly() async throws {
    let rig = Rig878Run()
    defer { rig.close() }
    var lines: [String] = []
    rig.receiver.log = { lines.append($0) }
    try await rig.send(.setup, age: 61)
    try await rig.send(.image, image: nil)
    // A press while a check runs.
    let gate = Gate878()
    let settings = rig.settings, keys = rig.keys
    rig.receiver.setupStep = {
        await gate.wait()
        return await RecogniseTableFlow.setupStep(settings: settings, credentials: keys)
    }
    rig.store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
    rig.receiver.receive()
    for _ in 0..<2000 where gate.calls == 0 { await Task.yield() }
    rig.store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
    rig.receiver.receive()
    for _ in 0..<200 { await Task.yield() }
    gate.isOpen = true
    gate.open()
    try await rig.settle()
    let none = CaptureTableReceiver(store: nil, host: rig.host)
    var noneLines: [String] = []
    none.log = { noneLines.append($0) }
    none.receive()
    #expect(lines == ["capture table handoff outcome=dropped reason=stale",
                      "capture table handoff outcome=dropped reason=missingImage",
                      "capture table setup outcome=dropped reason=checking"])
    #expect(noneLines == ["capture table handoff outcome=failed reason=noContainer"])
}
