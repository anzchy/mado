import AppKit
import Testing
import MadoApplication

@MainActor @Test func issue1254WorkingNoticeAndCancelFollowPinnedLayout() async throws {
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
            button.performClick(nil)
            #expect(!presenter.panel.isVisible)
            await task.value
            #expect(board.text == nil)
            presenter.dismiss()
        }
    }
}

@MainActor private final class Capture1254NoticeBoard: TextPasteboardWriting {
    var text: String?
    func copy(_ text: String) -> Bool { self.text = text; return true }
}
