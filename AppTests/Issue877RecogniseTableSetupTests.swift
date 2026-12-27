import AppKit
import CryptoKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #877 WI-3: View › 识别表格… with nothing set up (state 41 `setup`) or with Allow Cloud Recognition off (state 41
// `off`; `design/prototypes/picsee-browser/states/table-flow.html`, manifest sha256 pinned below). The dialog says
// nothing was sent; Set Up / Open Settings opens Settings at its group and the same dialog then waits with Continue
// Recognition; only that click goes on, and the consent dialog still applies. Every sheet is recorded instead of
// shown, so nothing here needs a key window, the screen's size or Full Keyboard Access.

/// The key the service would read; the test saves one "in Settings" while the dialog waits.
private actor Keys877: TableRecognitionCredentialStore {
    var key: String?
    init(_ key: String?) { self.key = key }
    func set(_ key: String?) { self.key = key }
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? { key }
}

@MainActor private final class Rig877App {
    let controller: CanvasWindowController
    let window: NSWindow
    let board = NSPasteboard(name: .init("mado.issue877.\(UUID().uuidString)"))
    let settings: Settings874F
    let keys: Keys877
    let transport = Transport874F()
    var guides: [NSAlert] = []
    var answerGuide: (@MainActor (Bool) -> Void)?
    var dismissedGuides: [NSAlert] = []
    var opened: [TableRecognitionSetupStep] = []
    var consentAlerts: [NSAlert] = []
    var answerConsent: (@MainActor (Bool) -> Void)?
    var notices: [NSAlert] = []
    var adapter: ViewerRecogniseTableAdapter { controller.recogniseTableAdapter }

    init(enabled: Bool = true, key: String? = nil, consent: Bool = true) throws {
        _ = NSApplication.shared
        let unavailable = Task<AccessServices, Error> { throw CancellationError() }
        controller = CanvasWindowController(pipeline: ImageIOPipeline(),
            preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
            motionPolicy: MotionPolicy(source: Motion874F()))
        window = try #require(controller.window)
        let settings = Settings874F(TableRecognitionOptions(cloudEnabled: enabled, endpoint: .deepSeek,
            consent: consent ? TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true) : nil))
        let keys = Keys877(key)
        let transport = self.transport
        self.settings = settings
        self.keys = keys
        board.clearContents()
        board.setString("before", forType: .string)
        let adapter = controller.recogniseTableAdapter
        adapter.pasteboard = board
        adapter.makeFlow = { clipboard, onChange in
            RecogniseTableFlow(settings: settings, credentials: keys, transport: transport, clipboard: clipboard,
                recordConsent: { host in
                    let current = await settings.options()
                    await settings.set(TableRecognitionOptions(cloudEnabled: current.cloudEnabled,
                        endpoint: current.endpoint, consent: TableRecognitionConsentRecord(host: host, granted: true)))
                }, report: { _ in }, onChange: onChange)
        }
        adapter.presentGuide = { [weak self] _, alert, answer in
            guard let self else { return }
            guides.append(alert)
            answerGuide = answer
        }
        adapter.dismissGuide = { [weak self] _, alert in guard let self else { return }; dismissedGuides.append(alert) }
        adapter.openSettings = { [weak self] step in guard let self else { return }; opened.append(step) }
        adapter.presentConsent = { [weak self] _, alert, answer in
            guard let self else { return }
            consentAlerts.append(alert)
            answerConsent = answer
        }
        adapter.presentWorking = { _, _, _ in }
        adapter.dismissWorking = { _, _ in }
        adapter.dismissConsent = { _, _ in }
        adapter.presentFailure = { [weak self] _, alert, _ in guard let self else { return }; notices.append(alert) }
    }

    func installPicture() throws {
        controller.installImage(DecodedImage(image: try picture874F(), sourcePixelSize: CGSize(width: 6, height: 4)),
                                fileURL: URL(fileURLWithPath: "/tmp/表格.png"))
    }

    func open(_ url: URL, pipeline: any ImagePipeline, item: ItemID) async throws {
        controller.session.openImage(url, maximumPixelSize: 64) {
            try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
        }
        try await waitUntil("\(url.lastPathComponent) is shown") {
            controller.session.imageLoader.phase == .settled
                && controller.session.imageLoader.presented?.key.itemID == item
                && controller.canvas.backdropFrame.image != nil
        }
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

    func settle() async throws {
        var seen: Task<Void, Never>?
        while let task = adapter.runTask, task != seen {
            seen = task
            await task.value
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    /// Clicks the shown first-use dialog's first button (true) or Cancel (false), as AppKit would: the sheet is over.
    func answer(_ first: Bool) throws {
        let answer = try #require(answerGuide, "no first-use dialog to answer")
        answerGuide = nil
        answer(first)
    }
}

private func text877(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }

private func catalogue877(_ key: String, _ language: String) throws -> String {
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

private let setupTitle877 = "Connect a recognition service first"
private let setupText877 = "You can continue once setup is done. No image has been sent yet."
private let setupFine877 = "Settings needs an access key for a recognition service. If you don't have one, Settings shows how to get it."
private let offTitle877 = "Cloud Recognition is off"
private let offText877 = "Turn on Allow Cloud Recognition in Settings to recognise tables. No image has been sent."

// MARK: - Not configured (state 41 `setup`)

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877NoKeyShowsTheFirstUseDialogAndSetUpWaitsForContinue() async throws {
    let rig = try Rig877App(consent: false)
    defer { rig.close() }
    try rig.installPicture()
    rig.adapter.start()
    try await rig.settle()
    let first = try #require(rig.guides.first, "the first-use dialog")
    #expect(rig.guides.count == 1)
    #expect(rig.notices.isEmpty, "the one-sentence notice of #874 is gone")
    #expect(first.messageText == text877(setupTitle877))
    #expect(first.informativeText == text877(setupText877) + "\n\n" + text877(setupFine877))
    #expect(first.buttons.map(\.title) == [text877("Set Up"), text877("Cancel")])
    #expect(first.alertStyle == .informational)
    #expect(!rig.adapter.canStart, "Recognise Table is unavailable under the dialog")
    #expect(await rig.transport.count == 0)

    // Set Up: Settings opens at 表格识别, and the same dialog waits with Continue Recognition.
    try rig.answer(true)
    #expect(rig.opened == [.connectService])
    #expect(rig.guides.count == 2)
    let waiting = try #require(rig.guides.last)
    #expect(waiting.messageText == text877(setupTitle877))
    #expect(waiting.informativeText == first.informativeText)
    #expect(waiting.buttons.map(\.title) == [text877("Continue Recognition"), text877("Cancel")])
    #expect(rig.adapter.flow?.state == .awaitingSetup(.connectService))

    // The key is saved in Settings. Nothing goes by itself.
    await rig.keys.set("sk-test-0001")
    try await Task.sleep(for: .milliseconds(150))
    #expect(await rig.transport.count == 0, "no automatic upload after setup")
    #expect(rig.consentAlerts.isEmpty)
    #expect(rig.guides.count == 2)

    // Continue Recognition: the consent dialog still applies, then one request.
    try rig.answer(true)
    try await rig.waitUntil("the consent dialog") { rig.answerConsent != nil }
    #expect(rig.consentAlerts.first?.messageText
            == String(format: text877("Send this image to %@ to recognise the table?"), "api.deepseek.com"))
    #expect(await rig.transport.count == 0)
    let agree = try #require(rig.answerConsent)
    agree(true)
    try await rig.settle()
    #expect(await rig.transport.count == 1)
    #expect(rig.adapter.panel != nil, "the result panel")
    #expect(rig.opened == [.connectService], "Continue opens nothing")
    #expect(rig.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877ContinueWithoutSetupShowsTheFirstUseDialogAgain() async throws {
    let rig = try Rig877App()
    defer { rig.close() }
    try rig.installPicture()
    rig.adapter.start()
    try await rig.settle()
    try rig.answer(true)
    try rig.answer(true)
    try await rig.settle()
    #expect(rig.guides.count == 3)
    #expect(rig.guides.last?.buttons.map(\.title) == [text877("Set Up"), text877("Cancel")])
    #expect(rig.adapter.flow?.state == .setupNeeded)
    #expect(await rig.transport.count == 0)
}

// MARK: - Allow Cloud Recognition off (state 41 `off`)

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877SwitchOffShowsTheOffDialogAndOpenSettingsWaitsForContinue() async throws {
    let rig = try Rig877App(enabled: false, key: "sk-test-0001")
    defer { rig.close() }
    try rig.installPicture()
    rig.adapter.start()
    try await rig.settle()
    let off = try #require(rig.guides.first, "the off dialog")
    #expect(rig.notices.isEmpty)
    #expect(off.messageText == text877(offTitle877))
    #expect(off.informativeText == text877(offText877))
    #expect(off.buttons.map(\.title) == [text877("Open Settings"), text877("Cancel")])
    #expect(off.alertStyle == .warning)
    #expect(await rig.transport.count == 0)

    try rig.answer(true)
    #expect(rig.opened == [.turnOnCloudRecognition], "Open Settings goes to the 云识别 group")
    let waiting = try #require(rig.guides.last)
    #expect(rig.guides.count == 2)
    #expect(waiting.messageText == text877(offTitle877))
    #expect(waiting.buttons.map(\.title) == [text877("Continue Recognition"), text877("Cancel")])
    await rig.settings.set(TableRecognitionOptions(cloudEnabled: true, endpoint: .deepSeek,
        consent: TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true)))
    try await Task.sleep(for: .milliseconds(150))
    #expect(await rig.transport.count == 0)
    try rig.answer(true)
    try await rig.settle()
    #expect(await rig.transport.count == 1, "consent was given before: Continue sends")
    #expect(rig.adapter.panel != nil)
}

// MARK: - Cancel and leaving the image

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["setup", "off"])
func issue877CancelAtEitherDialogSendsNothingAndRecogniseTableIsAvailableAgain(_ kind: String) async throws {
    for waiting in [false, true] {
        let rig = try Rig877App(enabled: kind == "setup", key: kind == "setup" ? nil : "sk-test-0001")
        defer { rig.close() }
        try rig.installPicture()
        rig.adapter.start()
        try await rig.settle()
        if waiting { try rig.answer(true) }
        try rig.answer(false)
        #expect(rig.adapter.flow?.state == .idle, "\(kind) waiting=\(waiting)")
        #expect(rig.adapter.canStart, "\(kind) waiting=\(waiting)")
        #expect(rig.opened.count == (waiting ? 1 : 0), "\(kind) waiting=\(waiting)")
        #expect(rig.guides.count == (waiting ? 2 : 1), "Cancel shows nothing more")
        await rig.keys.set("sk-test-0001")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await rig.transport.count == 0, "\(kind) waiting=\(waiting)")
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877MovingToAnotherImageWhileWaitingEndsTheRunAndItsDialog() async throws {
    let rig = try Rig877App()
    defer { rig.close() }
    let a = Pipeline874F(image: try picture874F()), b = Pipeline874F(image: try picture874F(8, 5))
    try await rig.open(URL(fileURLWithPath: "/tmp/877-A.png"), pipeline: a, item: a.item)
    rig.adapter.start()
    try await rig.settle()
    try rig.answer(true)
    let waiting = try #require(rig.guides.last)
    let lateContinue = try #require(rig.answerGuide)
    try await rig.open(URL(fileURLWithPath: "/tmp/877-B.png"), pipeline: b, item: b.item)
    try await rig.waitUntil("the waiting dialog ends") { rig.dismissedGuides.contains { $0 === waiting } }
    #expect(rig.adapter.flow?.state == .idle)
    await rig.keys.set("sk-test-0001")
    lateContinue(true)
    try await rig.settle()
    #expect(await rig.transport.count == 0, "A's image never goes once the viewer shows B")
    #expect(rig.adapter.canStart)
}

// MARK: - Wording: state 41 `setup` and `off`, both languages

private func stateFile877() throws -> String {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("design/prototypes/picsee-browser/states/table-flow.html")
    let data = try Data(contentsOf: file)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #expect(digest == "897cf6c2a7c89977c8418b7c7f5b054550b0691e9366acb3dfe0cfbb1c8b99b3", "manifest.json table-flow")
    return String(decoding: data, as: UTF8.self)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877DialogWordsAreStateFortyOnesInSimplifiedChinese() throws {
    let page = try stateFile877()
    let setup = try #require(page.split(separator: "\n").first { $0.contains("setup: () => dlg(") }.map(String.init))
    let off = try #require(page.split(separator: "\n").first { $0.contains("off: () => dlg(") }.map(String.init))
    let zh: (String) throws -> String = { try catalogue877($0, "zh-Hans") }
    for key in [setupTitle877, setupText877, setupFine877, "Set Up", "Cancel"] {
        let shown = try zh(key)
        #expect(setup.contains("'\(shown)'"), "state 41 setup has 「\(shown)」")
    }
    for key in [offTitle877, offText877, "Open Settings", "Cancel"] {
        let shown = try zh(key)
        #expect(off.contains("'\(shown)'"), "state 41 off has 「\(shown)」")
    }
    // The waiting dialog's button is the journey's 「继续识别」 (J6, spec #866 story 3).
    #expect(try zh("Continue Recognition") == "继续识别")
    #expect(page.contains("首次使用需要连接识别服务"))
    // English is present for every key.
    for key in [setupTitle877, setupText877, setupFine877, "Set Up", offTitle877, offText877, "Open Settings",
                "Continue Recognition"] {
        let english = try catalogue877(key, "en")
        #expect(!english.isEmpty, "\(key)")
    }
}

// MARK: - Layout: every dialog fits, both languages, light and dark

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue877BothDialogsFitInBothLanguagesAndAppearances(_ locale: String) throws {
    _ = NSApplication.shared
    let localize: (String) -> String = { (try? catalogue877($0, locale)) ?? "<missing \($0)>" }
    let cases: [(TableRecognitionSetupStep, Bool)] = [(.connectService, false), (.connectService, true),
                                                       (.turnOnCloudRecognition, false), (.turnOnCloudRecognition, true)]
    for (step, waiting) in cases {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let alert = ViewerRecogniseTableAdapter.setupAlert(step, waiting: waiting, localize: localize)
            alert.window.appearance = NSAppearance(named: appearance)
            alert.layout()
            let test = "issue877BothDialogsFitInBothLanguagesAndAppearances-\(locale)-\(step)-\(waiting)-\(appearance.rawValue)"
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            let views = all(try #require(alert.window.contentView))
            let labels = views.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
            let shown = Set(labels.map(\.stringValue))
            #expect(shown.contains(alert.messageText), "\(test): the title is shown")
            #expect(shown.contains(alert.informativeText), "\(test): the text is shown")
            #expect(!alert.messageText.hasPrefix("<missing"), "\(test)")
            for label in labels {
                expectLayoutFits(layoutLabelMeasure(label.stringValue, font: try #require(label.font),
                                                    frame: label.frame.size),
                                 view: label, shown: label.stringValue, locale: locale, test: test)
            }
            #expect(alert.buttons.count == 2, "\(test)")
            for button in alert.buttons {
                #expect(!button.title.hasPrefix("<missing"), "\(test)")
                let font = try #require(button.font)
                let textWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
                expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                                                     textWidth: textWidth, frame: button.frame.size),
                                 view: button, shown: button.title, locale: locale, test: test)
            }
        }
    }
}

// MARK: - Where Set Up and Open Settings go (the default openSettings)

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877SetUpOpensTableRecognitionAndOpenSettingsOpensCloudRecognition() {
    #expect(ViewerRecogniseTableAdapter.settingsGroup(for: .connectService) == .tableRecognition)
    #expect(ViewerRecogniseTableAdapter.settingsGroup(for: .turnOnCloudRecognition) == .cloudRecognition)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877ASwitchRefusalAtSendTimeBringsBackTheOffDialog() async throws {
    // The checks pass and consent is asked; the switch goes off while the dialog is up. The service refuses before
    // sending and the off dialog appears, with its image still waiting.
    let rig = try Rig877App(key: "sk-test-0001", consent: false)
    defer { rig.close() }
    try rig.installPicture()
    rig.adapter.start()
    try await rig.waitUntil("the consent dialog") { rig.answerConsent != nil }
    await rig.settings.set(TableRecognitionOptions(cloudEnabled: false, endpoint: .deepSeek, consent: nil))
    let agree = try #require(rig.answerConsent)
    agree(true)
    try await rig.settle()
    #expect(rig.guides.last?.messageText == text877(offTitle877))
    #expect(rig.adapter.flow?.state == .cloudOff)
    #expect(await rig.transport.count == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["setup", "off"])
func issue877MovingToAnotherImageAtTheFirstDialogEndsItAndALateSetUpOpensNothing(_ kind: String) async throws {
    let rig = try Rig877App(enabled: kind == "setup", key: kind == "setup" ? nil : "sk-test-0001")
    defer { rig.close() }
    let a = Pipeline874F(image: try picture874F()), b = Pipeline874F(image: try picture874F(8, 5))
    try await rig.open(URL(fileURLWithPath: "/tmp/877-A.png"), pipeline: a, item: a.item)
    rig.adapter.start()
    try await rig.settle()
    let first = try #require(rig.guides.first)
    let late = try #require(rig.answerGuide)
    try await rig.open(URL(fileURLWithPath: "/tmp/877-B.png"), pipeline: b, item: b.item)
    try await rig.waitUntil("the dialog ends") { rig.dismissedGuides.contains { $0 === first } }
    late(true)
    #expect(rig.opened.isEmpty, "\(kind): a late Set Up / Open Settings for A opens nothing")
    #expect(rig.adapter.flow?.state == .idle)
    #expect(rig.adapter.canStart)
    #expect(await rig.transport.count == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue877ClosingTheWindowWhileWaitingSendsNothing() async throws {
    let rig = try Rig877App()
    try rig.installPicture()
    rig.adapter.start()
    try await rig.settle()
    try rig.answer(true)
    let late = try #require(rig.answerGuide)
    rig.close()
    await rig.keys.set("sk-test-0001")
    late(true)
    try await Task.sleep(for: .milliseconds(150))
    #expect(rig.adapter.flow == nil, "the window's run is gone")
    #expect(await rig.transport.count == 0)
}
