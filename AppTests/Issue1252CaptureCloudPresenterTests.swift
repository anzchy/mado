import AppKit
import Testing
import MadoApplication

@MainActor private final class Capture1252Pasteboard: TextPasteboardWriting {
    var changeCount = 1
    var text: String?
    func copy(_ text: String) -> Bool { self.text = text; changeCount += 1; return true }
    func copyText(_ text: String) -> TextCopyResult { copy(text) ? .copied : .failed(clipboardIntact: true) }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1252CaptureNoticeAndPanelShowAllFallbackReasonsAtScreenCorner() async throws {
    _ = NSApplication.shared
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
    for locale in ["en", "zh-Hans"] {
        let catalog = try captureCatalog(locale)
        let engine = catalog["On-device Recognition"] ?? "On-device Recognition"
        for (reason, key) in [
            (CloudFallbackReason.quota, "Baidu quota used up"),
            (.auth, "Baidu keys not valid"), (.offline, "No network"),
            (.timeout, "Baidu timed out"), (.failure, "Baidu failed")
        ] {
            let shown = catalog[key] ?? key
            let copied = catalog["Copied %lld characters"] ?? "Copied %lld characters"
            let strings = CaptureRecogniseTextStrings(
                copied: { copied.replacingOccurrences(of: "%lld", with: String($0)) },
                noText: "No text", failed: "Failed", clipboardMayHaveChanged: "Clipboard changed",
                engine: { _ in engine }, reason: { _ in shown })
            let clipboard = Capture1252Pasteboard()
            let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
                TextRecognitionResult(text: "sample text", characterCount: 11, engine: .onDevice,
                                      isEmpty: false, fallbackReason: reason)
            }, pasteboard: clipboard, strings: strings, announce: { _ in })
            let task = presenter.present(png: Data([1]), visibleFrame: visible)
            await task.value
            let notice = try #require(presenter.overlay.noticeView)
            #expect(clipboard.text == "sample text")
            #expect(notice.engineTag.stringValue == engine)
            #expect(notice.reasonLabel.stringValue == "· " + shown)
            let noticeFrame = presenter.panel.convertToScreen(notice.convert(notice.bounds, to: nil))
            #expect(abs(noticeFrame.maxX - (visible.maxX - 20)) <= 1)
            #expect(abs(noticeFrame.minY - (visible.minY + 20)) <= 1)
            expectLayoutFits(layoutLabelMeasure(notice.reasonLabel.stringValue,
                font: try #require(notice.reasonLabel.font), frame: notice.reasonLabel.frame.size),
                view: notice.reasonLabel, shown: shown, locale: locale, test: "issue1252CaptureNoticeReason")
            notice.onOpen?()
            let panel = try #require(presenter.overlay.panelView)
            #expect(panel.reasonLabel.stringValue == "· " + shown)
            expectLayoutFits(layoutLabelMeasure(panel.reasonLabel.stringValue,
                font: try #require(panel.reasonLabel.font), frame: panel.reasonLabel.frame.size),
                view: panel.reasonLabel, shown: shown, locale: locale, test: "issue1252CapturePanelReason")
            presenter.dismiss()
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252CaptureTextLaunchUsesBackgroundMarkWithoutArgument() {
    let configuration = CaptureMadoLauncher.backgroundConfiguration()
    #expect(!configuration.activates)
    #expect(configuration.arguments.isEmpty)
}

private final class Capture1252LaunchMark: CaptureBackgroundLaunchMarkPort, @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func write(now: Date) -> Bool { lock.withLock { value = true }; return true }
    func take(now: Date) -> Bool { lock.withLock { let old = value; value = false; return old } }
    func clear() { lock.withLock { value = false } }
    func clear(writtenAt: Date) { clear() }
}

private struct Capture1252OpenFailure: Error {}
@Test(.timeLimit(.minutes(2))) func issue1252Fix2OpenFailureClearsOneShotMark() async {
    let mark = Capture1252LaunchMark()
    let launcher = CaptureMadoLauncher(
        helperBundle: URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app"),
        openTextInBackground: { _ in throw Capture1252OpenFailure() },
        textLaunchMark: mark, isRunning: { _ in false }, log: { _ in })
    await #expect(throws: Capture1252OpenFailure.self) { try await launcher.deliverTextRequest() }
    #expect(!mark.take(now: Date()))
}

private final class Capture1252Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); defer { lock.unlock() }; value += 1 }
    func read() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

private final class Capture1252SelectedAt: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval?
    func set(_ time: TimeInterval) { lock.lock(); defer { lock.unlock() }; value = time }
    func read() -> TimeInterval? { lock.lock(); defer { lock.unlock() }; return value }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252Fix1DeadlineStartsWhenSelectionCompletes() async throws {
    _ = NSApplication.shared
    var clock: TimeInterval = 100
    let selected = Capture1252SelectedAt()
    let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
        TextRecognitionResult(text: "local", characterCount: 5, engine: .onDevice, isEmpty: false)
    }, pasteboard: Capture1252Pasteboard(), announce: { _ in })
    presenter.continuousTime = { clock }
    presenter.cloudRecognise = { _, selectedAt in
        selected.set(selectedAt)
        return TextRecognitionResult(text: "cloud", characterCount: 5, engine: .cloud, isEmpty: false)
    }
    let ticket = presenter.ticket()
    let task = try #require(try await presenter.recognise(ticket: ticket, read: {
        clock = 106 // Screen read ended six seconds after the selection completed.
        return (Data([1]), NSRect(x: 0, y: 0, width: 1440, height: 900))
    }))
    await task.value
    #expect(selected.read() == 100)
    presenter.dismiss()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1252TableTextOnlyStaysOnDeviceWhileCaptureMayUseCloud() async {
    _ = NSApplication.shared
    let calls = Capture1252Calls()
    let clipboard = Capture1252Pasteboard()
    let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
        TextRecognitionResult(text: "local", characterCount: 5, engine: .onDevice, isEmpty: false)
    }, pasteboard: clipboard, announce: { _ in })
    presenter.cloudRecognise = { _, _ in
        calls.add()
        return TextRecognitionResult(text: "cloud", characterCount: 5, engine: .cloud, isEmpty: false)
    }
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    await presenter.present(png: Data([1]), visibleFrame: frame, useCloud: false).value
    #expect(clipboard.text == "local")
    #expect(calls.read() == 0)
    await presenter.present(png: Data([2]), visibleFrame: frame).value
    #expect(clipboard.text == "cloud")
    #expect(calls.read() == 1)
    presenter.dismiss()
}
