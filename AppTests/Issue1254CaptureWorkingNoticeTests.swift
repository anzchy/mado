import AppKit
import Testing
import MadoApplication

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254WorkingNoticeIsReachableAndCancelableThroughAccessibility() async throws {
    _ = NSApplication.shared
    for locale in ["zh-Hans", "en"] {
        let catalog = try captureCatalog(locale)
        let working = catalog["Recognising text…"] ?? "Recognising text…"
        let cancel = catalog["Cancel"] ?? "Cancel"
        var strings = CaptureRecogniseTextStrings(copied: { "\($0)" }, noText: "none",
            failed: "failed", clipboardMayHaveChanged: "changed", engine: { _ in "local" })
        strings.working = working
        strings.cancel = cancel
        let board = Capture1254NoticeBoard()
        var tick: (@MainActor () -> Void)?
        let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
            TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice, isEmpty: false)
        }, pasteboard: board, strings: strings, scheduleWorking: { _, action in tick = action },
            announce: { _ in })
        presenter.continuousTime = { 10.5 }
        let task = presenter.present(png: Data([1]), visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                     useCloud: false, selectedAt: 10)
        tick?()
        let root = try #require(presenter.panel.contentView)
        let workingView = try #require((root.accessibilityChildren() ?? []).compactMap { $0 as? CaptureWorkingNoticeView }.first)
        let children = (workingView.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        let text = try #require(children.compactMap { $0 as? NSTextField }.first)
        let button = try #require(children.compactMap { $0 as? NSButton }.first)
        #expect(text.stringValue == working)
        #expect(button.accessibilityRole() == .button)
        #expect(button.accessibilityLabel() == cancel)
        #expect(button.accessibilityPerformPress())
        #expect((root.accessibilityChildren() ?? []).compactMap { $0 as? CaptureWorkingNoticeView }.isEmpty)
        await task.value
        #expect(board.text == nil)
        presenter.dismiss()
    }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254WorkingNoticeAndCancelFollowPinnedLayout() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    for locale in ["zh-Hans", "en"] {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let catalog = try captureCatalog(locale)
            let working = catalog["Recognising text…"] ?? "Recognising text…"
            let cancel = catalog["Cancel"] ?? "Cancel"
            var strings = CaptureRecogniseTextStrings(copied: { "\($0)" }, noText: "none",
                failed: "failed", clipboardMayHaveChanged: "changed", engine: { _ in "local" })
            strings.working = working
            strings.cancel = cancel
            var now: TimeInterval = 10
            var tick: (@MainActor () -> Void)?
            let board = Capture1254NoticeBoard()
            let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
                TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice, isEmpty: false)
            }, pasteboard: board, strings: strings, scheduleWorking: { _, action in tick = action },
                announce: { _ in })
            presenter.continuousTime = { now }
            presenter.panel.appearance = NSAppearance(named: appearance)
            let task = presenter.present(png: Data([1]), visibleFrame: frame, useCloud: false)
            now = 10.5
            tick?()
            let notice = try #require(presenter.overlay.subviews.first {
                $0.identifier?.rawValue == "capture-text.working"
            })
            let label = try #require(notice.subviews.compactMap { $0 as? NSTextField }.first)
            let button = try #require(notice.subviews.compactMap { $0 as? NSButton }.first)
            #expect(label.stringValue == working)
            #expect(button.title == cancel)
            #expect(button.accessibilityLabel() == cancel)
            #expect(!presenter.panel.canBecomeKey)
            #expect(abs(notice.frame.height - 34) <= 1)
            #expect(abs(notice.frame.maxX - (presenter.overlay.bounds.maxX - 20)) <= 1)
            expectLayoutFits(layoutLabelMeasure(working, font: try #require(label.font),
                frame: label.frame.size), view: label, shown: working, locale: locale, test: "issue1254Working")
            try issue1254ClickCancel(button, in: presenter.panel)
            #expect(!presenter.panel.isVisible)
            await task.value
            #expect(board.text == nil)
            presenter.dismiss()
        }
    }
}

@MainActor private final class Capture1254NoticeBoard: TextPasteboardWriting {
    var changeCount = 1
    var text: String?
    func copy(_ text: String) -> Bool { self.text = text; changeCount += 1; return true }
}

@MainActor private func issue1254ClickCancel(_ button: NSButton, in panel: CaptureRecogniseTextPanel) throws {
    #expect(panel.isVisible)
    #expect(!panel.isKeyWindow)
    let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    let frameView = try #require(panel.contentView?.superview)
    #expect(frameView.hitTest(frameView.convert(centre, from: nil)) === button)
    let time = ProcessInfo.processInfo.systemUptime
    let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: centre, modifierFlags: [],
        timestamp: time + 0.01, windowNumber: panel.windowNumber, context: nil,
        eventNumber: 2, clickCount: 1, pressure: 0))
    let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: centre, modifierFlags: [],
        timestamp: time, windowNumber: panel.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    NSApp.postEvent(up, atStart: false)
    panel.sendEvent(down)
}

@MainActor private final class Capture1254ChangedBoard: TextPasteboardWriting {
    var changeCount = 1
    var text: String?
    func copy(_ text: String) -> Bool { self.text = text; changeCount += 1; return true }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254SelectionTicketShowsWorkingDuringSlowRead() throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    var now: TimeInterval = 10
    var tick: (@MainActor () -> Void)?
    let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
        TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice, isEmpty: false)
    }, pasteboard: Capture1254NoticeBoard(), scheduleWorking: { _, action in tick = action },
        announce: { _ in })
    presenter.continuousTime = { now }
    _ = presenter.ticket(visibleFrame: frame)
    now = 10.5
    tick?()
    let notice = try #require(presenter.overlay.subviews.first {
        $0.identifier?.rawValue == "capture-text.working"
    })
    #expect(presenter.panel.isVisible)
    #expect(abs(notice.frame.maxX - (presenter.overlay.bounds.maxX - 20)) <= 1)
    presenter.dismiss()
    #expect(!presenter.panel.isVisible)
}

private actor Capture1254ReadGate {
    private var entered = false
    private var observer: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func read() async {
        entered = true
        observer?.resume(); observer = nil
        await withCheckedContinuation { release = $0 }
    }
    func waitEntered() async {
        if entered { return }
        await withCheckedContinuation { observer = $0 }
    }
    func open() { release?.resume(); release = nil }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254CancelDuringSlowReadDropsItsLateImage() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let gate = Capture1254ReadGate()
    let board = Capture1254NoticeBoard()
    var now: TimeInterval = 10
    var tick: (@MainActor () -> Void)?
    let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
        TextRecognitionResult(text: "late", characterCount: 4, engine: .onDevice, isEmpty: false)
    }, pasteboard: board, scheduleWorking: { _, action in tick = action }, announce: { _ in })
    presenter.continuousTime = { now }
    let ticket = presenter.ticket(visibleFrame: frame)
    let operation = Task {
        try await presenter.recognise(ticket: ticket, read: {
            await gate.read()
            return (Data([1]), frame)
        })
    }
    await gate.waitEntered()
    now = 10.5
    tick?()
    let notice = try #require(presenter.overlay.subviews.first {
        $0.identifier?.rawValue == "capture-text.working"
    })
    let button = try #require(notice.subviews.compactMap { $0 as? NSButton }.first)
    try issue1254ClickCancel(button, in: presenter.panel)
    #expect(!presenter.panel.isVisible)
    await gate.open()
    #expect(try await operation.value == nil)
    #expect(board.text == nil)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1254NotCopiedNoticeAndPanelFitWithFallbackReasons() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    for locale in ["zh-Hans", "en"] {
        let catalog = try captureCatalog(locale)
        let template = catalog["Recognised %lld characters · Not copied"] ?? "Recognised %lld characters · Not copied"
        for (reason, key) in [(CloudFallbackReason.quota, "Baidu quota used up"),
                              (.auth, "Baidu keys not valid"), (.offline, "No network"),
                              (.timeout, "Baidu timed out"), (.failure, "Baidu failed")] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                var strings = CaptureRecogniseTextStrings(copied: { "\($0)" }, noText: "none",
                    failed: "failed", clipboardMayHaveChanged: "changed", engine: { _ in
                        catalog["On-device Recognition"] ?? "On-device Recognition"
                    }, reason: { _ in catalog[key] ?? key })
                strings.notCopied = { template.replacingOccurrences(of: "%lld", with: String($0)) }
                let board = Capture1254ChangedBoard()
                let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
                    TextRecognitionResult(text: "sample", characterCount: 6, engine: .onDevice,
                                          isEmpty: false, fallbackReason: reason)
                }, pasteboard: board, strings: strings, announce: { _ in })
                presenter.panel.appearance = NSAppearance(named: appearance)
                let task = presenter.present(png: Data([1]), visibleFrame: frame, useCloud: false)
                board.changeCount = 2
                await task.value
                let notice = try #require(presenter.overlay.noticeView)
                #expect(notice.messageLabel.stringValue == strings.notCopied(6))
                #expect(board.text == nil)
                for label in [notice.messageLabel, notice.engineTag, notice.reasonLabel] {
                    let font = try #require(label.font)
                    let textWidth = (label.stringValue as NSString).size(withAttributes: [.font: font]).width
                    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: textWidth, textWidth: textWidth,
                        frame: label.frame.size), view: label, shown: label.stringValue, locale: locale,
                        test: "issue1254NotCopied")
                }
                notice.onOpen?()
                let panel = try #require(presenter.overlay.panelView)
                #expect(panel.textView.string == "sample")
                #expect(panel.reasonLabel.stringValue == "· " + (catalog[key] ?? key))
                presenter.dismiss()
            }
        }
    }
}
