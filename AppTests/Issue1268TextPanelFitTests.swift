import AppKit
import Foundation
import Testing
import MadoApplication

@MainActor private enum I1268Catalog {
    private static var cache: [String: String] = [:]
    static func text(_ key: String, locale: String) throws -> String {
        let cacheKey = locale + ":" + key
        if let value = cache[cacheKey] { return value }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("App/Resources/Localizable.xcstrings"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let item = try #require((json["strings"] as? [String: Any])?[key] as? [String: Any])
        let localizations = try #require(item["localizations"] as? [String: Any])
        let localization = try #require(localizations[locale] as? [String: Any])
        let value = try #require((localization["stringUnit"] as? [String: Any])?["value"] as? String)
        cache[cacheKey] = value
        return value
    }
}

@MainActor private func i1268Panel(width: Int, locale: String, engine: String, reason: String? = nil,
                                    table: Bool = true) throws -> (RecogniseTextOverlay, RecogniseTextPanelView) {
    let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: width + 40, height: 600))
    overlay.showPanel(text: "text", engine: try I1268Catalog.text(engine, locale: locale), reason: reason,
        onEdit: nil, onCopy: nil, onClose: nil, onRecogniseTable: table ? {} : nil)
    let panel = try #require(overlay.panelView)
    panel.titleLabel.stringValue = try I1268Catalog.text("Recognised Text", locale: locale)
    panel.copyButton.title = try I1268Catalog.text("Copy", locale: locale)
    panel.recogniseTableButton.title = try I1268Catalog.text("Recognise as Table", locale: locale)
    panel.footerLabel.stringValue = try I1268Catalog.text("You can edit before copying again", locale: locale)
    overlay.layoutSubtreeIfNeeded()
    panel.layoutSubtreeIfNeeded()
    return (overlay, panel)
}

@MainActor private func i1268CellMeasure(_ field: NSTextField) throws -> LayoutMeasure {
    let cell = try #require(field.cell)
    let drawingRect = cell.drawingRect(forBounds: NSRect(origin: .zero, size: field.frame.size))
    return layoutLabelMeasure(field.stringValue, font: try #require(field.font), frame: drawingRect.size)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268EnglishHeaderFitsBeforeOldSwitch() throws {
    _ = NSApplication.shared
    let (_, panel) = try i1268Panel(width: 260, locale: "en", engine: "On-device Recognition")
    #expect(!panel.titleLabel.frame.intersects(panel.engineTag.frame))
    #expect(!panel.engineTag.frame.intersects(panel.closeButton.frame))
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268EnglishHintFitsBesideTableButton() throws {
    _ = NSApplication.shared
    let (_, panel) = try i1268Panel(width: 300, locale: "en", engine: "On-device Recognition")
    let measure = layoutLabelMeasure(panel.footerLabel.stringValue, font: try #require(panel.footerLabel.font),
                                     frame: panel.footerLabel.frame.size)
    expectLayoutFits(measure, view: panel.footerLabel, shown: panel.footerLabel.stringValue,
                     locale: "en", test: "issue1268EnglishHint")
}

@MainActor @Test(.timeLimit(.minutes(10))) func issue1268EveryWidthFitsInBothLanguages() throws {
    _ = NSApplication.shared
    let reasons = ["Baidu quota used up", "Baidu keys not valid", "No network", "Baidu timed out", "Baidu failed"]
    for locale in ["en", "zh-Hans"] {
        let copied = try I1268Catalog.text("Copied", locale: locale)
        for engine in ["On-device Recognition", "Baidu Cloud Recognition"] {
            for reasonKey in [nil] + reasons.map(Optional.some) {
                let reason = try reasonKey.map { try I1268Catalog.text($0, locale: locale) }
                for table in [false, true] {
                    var firstFailure: String?
                    var lastRows: String?
                    var switches: [String] = []
                    for width in 198...380 {
                        let (overlay, panel) = try i1268Panel(width: width, locale: locale, engine: engine,
                                                               reason: reason, table: table)
                        let restingHeight = panel.frame.height
                        let vertical = panel.verticalLayout(at: CGFloat(width))
                        let rows = "header=\(vertical.stackedHeader) footer=\(vertical.stackedFooter) height=\(Int(vertical.height))"
                        if rows != lastRows { switches.append("\(width):\(rows)"); lastRows = rows }
                        for copiedState in [false, true] {
                            if copiedState { panel.showCopiedConfirmation(true); panel.footerLabel.stringValue = copied }
                            panel.layoutSubtreeIfNeeded()
                            let visible: [(String, NSView)] = [
                                ("title", panel.titleLabel), ("tag", panel.engineTag),
                                ("close", panel.closeButton), ("editor", panel.scrollView),
                                ("hint", panel.footerLabel), ("copy", panel.copyButton)
                            ] + (reason == nil ? [] : [("reason", panel.reasonLabel)])
                              + (table ? [("table", panel.recogniseTableButton)] : [])
                            let label = "\(locale) \(engine) \(reasonKey ?? "none") table=\(table) copied=\(copiedState) width=\(width)"
                            var failures: [String] = []
                            for (index, item) in visible.enumerated() {
                                if !panel.bounds.contains(item.1.frame) { failures.append("\(item.0) outside") }
                                for other in visible.dropFirst(index + 1) where item.1.frame.intersects(other.1.frame) {
                                    failures.append("\(item.0) overlaps \(other.0)")
                                }
                            }
                            for (name, field) in [("title", panel.titleLabel), ("tag", panel.engineTag),
                                                   ("hint", panel.footerLabel)] + (reason == nil ? [] : [("reason", panel.reasonLabel)]) {
                                let measure = try i1268CellMeasure(field)
                                if !measure.fits { failures.append("\(name) clipped \(measure)") }
                            }
                            for (name, button) in [("copy", panel.copyButton)] {
                                let font = try #require(button.font)
                                let textWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
                                let measure = layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                                                                  textWidth: textWidth, frame: button.frame.size)
                                if !measure.fits { failures.append("\(name) clipped \(measure)") }
                            }
                            if panel.scrollView.frame.height != 150 { failures.append("editor height") }
                            if panel.frame.height != panel.verticalLayout(at: CGFloat(width)).height { failures.append("layout height") }
                            if panel.frame.height != restingHeight { failures.append("copy jump") }
                            if width == 380 && panel.frame.height != (reason == nil ? 242 : 268) {
                                failures.append("380 pt design height")
                            }
                            if let failure = failures.first, firstFailure == nil { firstFailure = "\(label): \(failure)" }
                        }
                        overlay.clear()
                    }
                    print("i1268-switches \(locale) \(engine) \(reasonKey ?? "none") table=\(table): \(switches.joined(separator: ", "))")
                    #expect(firstFailure == nil, "\(firstFailure ?? "")")
                }
            }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268Fix1WindowReflowsWhilePanelOpen() async throws {
    for locale in ["en", "zh-Hans"] {
        for table in [false, true] {
            let h = try await Fix5bHarness()
            h.window.isReleasedWhenClosed = false
            defer { h.close() }
            h.window.setContentSize(NSSize(width: 900, height: 360))
            try await h.reset(inspector: false)
            let originalMinimum = h.window.contentMinSize
            try await h.recognise()
            let overlay = try #require(h.overlay)
            let panel = try h.openPanel()
            panel.titleLabel.stringValue = try I1268Catalog.text("Recognised Text", locale: locale)
            panel.engineTag.stringValue = try I1268Catalog.text("On-device Recognition", locale: locale)
            panel.footerLabel.stringValue = try I1268Catalog.text("You can edit before copying again", locale: locale)
            panel.copyButton.title = try I1268Catalog.text("Copy", locale: locale)
            panel.recogniseTableButton.title = try I1268Catalog.text("Recognise as Table", locale: locale)
            panel.recogniseTableButton.isHidden = !table
            panel.needsLayout = true
            h.controller.recogniseTextAdapter.relayout()
            let ownHeight: CGFloat = 360
            for (width, inspector) in [(CGFloat(360), false), (360, true), (900, true), (900, false)] {
                h.window.setContentSize(NSSize(width: width, height: ownHeight))
                h.controller.session.setInspectorVisible(inspector)
                h.controller.showInspector(inspector)
                h.chrome.layoutSubtreeIfNeeded()
                h.controller.recogniseTextAdapter.relayout()
                let label = "\(locale) table=\(table) width=\(width) inspector=\(inspector)"
                #expect(panel.frame.maxY <= overlay.bounds.maxY - 20, "\(label): panel remains in content")
                #expect(panel.scrollView.frame.height > 0, "\(label): editor remains scrollable")
                #expect(panel.frame.height == panel.verticalLayout(at: panel.frame.width).height, "\(label): planned height")
                #expect(!h.windowFrame(panel).intersects(h.windowFrame(h.zoomPod)), "\(label): clear of zoom")
            }
            panel.closeButton.performClick(nil)
            #expect(h.window.contentMinSize == originalMinimum, "\(locale) table=\(table): minimum restored")
            #expect((h.window.contentView?.bounds.height ?? 0) >= ownHeight,
                    "\(locale) table=\(table): user's window height is not shrunk")
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268Fix1LowContentKeepsPanelInsideByScrollingEditor() throws {
    _ = NSApplication.shared
    let overlay = RecogniseTextOverlay(frame: NSRect(x: 0, y: 0, width: 300, height: 260))
    overlay.placement = { RecogniseTextPlacement(trailingEdge: nil,
        obstacles: [NSRect(x: 0, y: 0, width: 300, height: 60)]) }
    overlay.showPanel(text: String(repeating: "text\n", count: 80), engine: "On-device Recognition",
                      onEdit: nil, onCopy: nil, onClose: nil, onRecogniseTable: {})
    overlay.layoutSubtreeIfNeeded()
    let panel = try #require(overlay.panelView)
    #expect(panel.frame.maxY <= overlay.bounds.maxY - 20)
    #expect(panel.scrollView.frame.height > 0)
    #expect(panel.scrollView.frame.height < 150)
    for view in [panel.titleLabel, panel.engineTag, panel.closeButton, panel.footerLabel,
                 panel.recogniseTableButton, panel.copyButton] {
        #expect(panel.bounds.contains(view.frame))
        #expect(!view.frame.intersects(panel.scrollView.frame))
    }
    overlay.frame.size.height = 200
    overlay.layoutSubtreeIfNeeded()
    #expect(panel.frame.minY >= overlay.bounds.minY)
    #expect(panel.frame.maxY <= overlay.bounds.maxY - 20)
    #expect(panel.scrollView.frame.height > 0)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268OverlayUsesMeasuredHeightBesideInspector() async throws {
    let harness = try await Fix5bHarness()
    defer { harness.close() }
    harness.window.setContentSize(NSSize(width: 540, height: 600))
    try await harness.reset(inspector: true)
    try await harness.recognise()
    let overlay = try #require(harness.overlay)
    let panel = try harness.openPanel()
    overlay.layoutSubtreeIfNeeded()
    #expect(panel.frame.width == 280)
    #expect(panel.frame.height == panel.verticalLayout(at: panel.frame.width).height)
    #expect(panel.frame == overlay.plannedPanelFrame())
    #expect(!harness.windowFrame(panel).intersects(harness.windowFrame(harness.zoomPod)))
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268Fix1bRestoresFirstHeightAfterAppGrowth() async throws {
    for (name, startHeight, narrow) in [("opening", CGFloat(240), false),
                                        ("narrow", 360, true), ("twice", 240, true)] {
        let h = try await Fix5bHarness()
        h.window.isReleasedWhenClosed = false
        defer { h.close() }
        let originalMinimum = NSSize(width: h.window.contentMinSize.width, height: 200)
        h.window.contentMinSize = originalMinimum
        h.window.setContentSize(NSSize(width: 900, height: startHeight))
        #expect(abs((h.window.contentView?.bounds.height ?? 0) - startHeight) < 1, "\(name): starting height")
        try await h.reset(inspector: false)
        try await h.recognise()
        let minimumBeforePanel = h.window.contentMinSize
        let panel = try h.openPanel()
        let first = try #require(h.window.contentView?.bounds.height)
        if startHeight < 340 { #expect(first > startHeight, "\(name): growth on opening") }
        var last = first
        if narrow {
            h.window.setContentSize(NSSize(width: 360, height: first))
            h.controller.recogniseTextAdapter.relayout()
            last = try #require(h.window.contentView?.bounds.height)
            #expect(last > first, "\(name): later growth at 360 pt")
        }
        panel.closeButton.performClick(nil)
        let closed = try #require(h.window.contentView?.bounds.height)
        let expectedWidth: CGFloat = narrow ? 360 : 900
        #expect(abs(closed - startHeight) < 1, "\(name): return to height before first Mado growth")
        #expect(abs((h.window.contentView?.bounds.width ?? 0) - expectedWidth) < 1, "\(name): keep current width")
        #expect(h.window.contentMinSize == minimumBeforePanel, "\(name): restore original minimum")
        print("i1268-fix1b \(name): start=\(startHeight) first=\(first) last=\(last) closed=\(closed) width=\(expectedWidth)")
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue1268Fix1bUserHeightAndOtherClosePaths() async throws {
    for action in ["user-taller", "annotate", "window-close"] {
        let h = try await Fix5bHarness()
        h.window.isReleasedWhenClosed = false
        defer { h.close() }
        let originalMinimum = NSSize(width: h.window.contentMinSize.width, height: 200)
        h.window.contentMinSize = originalMinimum
        h.window.setContentSize(NSSize(width: 900, height: 240))
        try await h.reset(inspector: false)
        try await h.recognise()
        let minimumBeforePanel = h.window.contentMinSize
        let panel = try h.openPanel()
        let grown = try #require(h.window.contentView?.bounds.height)
        #expect(grown > 240)
        var userHeight = grown
        if action == "user-taller" {
            userHeight = grown + 80
            h.window.setContentSize(NSSize(width: 900, height: userHeight))
            panel.closeButton.performClick(nil)
        } else if action == "annotate" {
            h.controller.recogniseTextAdapter.leaveForAnnotate()
        } else {
            h.window.close()
        }
        let closed = try #require(h.window.contentView?.bounds.height)
        let expected: CGFloat = action == "user-taller" ? userHeight : 240
        #expect(abs(closed - expected) < 1, "\(action): only Mado's growth is undone")
        #expect(h.window.contentMinSize == minimumBeforePanel, "\(action): restore original minimum")
        print("i1268-fix1b \(action): start=240 grown=\(grown) user=\(userHeight) closed=\(closed)")
    }
}

// #1268 fix 2 (M2): the Capture helper sizes its window from the panel's measured height, so a fallback reason keeps
// the 150 pt editor inside the window at the screen corner; without a reason nothing moves.
@MainActor private final class I1268CapturePasteboard: TextPasteboardWriting {
    var changeCount = 1
    func copy(_ text: String) -> Bool { changeCount += 1; return true }
    func copyText(_ text: String) -> TextCopyResult { copy(text) ? .copied : .failed(clipboardIntact: true) }
}

@MainActor @Test(.timeLimit(.minutes(5))) func issue1268Fix2CaptureReasonPanelKeepsEditorInWindow() async throws {
    _ = NSApplication.shared
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let reasons: [(CloudFallbackReason?, String?)] = [
        (nil, nil), (.quota, "Baidu quota used up"), (.auth, "Baidu keys not valid"),
        (.offline, "No network"), (.timeout, "Baidu timed out"), (.failure, "Baidu failed")
    ]
    for locale in ["en", "zh-Hans"] {
        let catalog = try captureCatalog(locale)
        for engine in [TextRecognitionEngine.onDevice, .cloud] {
            let engineKey = engine == .onDevice ? "On-device Recognition" : "Baidu Cloud Recognition"
            let engineName = catalog[engineKey] ?? engineKey
            for (reason, key) in reasons {
                let shown = key.map { catalog[$0] ?? $0 }
                // A reason means the on-device fallback ran; RecogniseTextModel keeps none for a cloud result.
                if engine == .cloud, reason != nil { continue }
                for table in [true, false] {
                    let label = "\(locale) \(engine) reason=\(key ?? "none") table=\(table)"
                    let strings = CaptureRecogniseTextStrings(
                        copied: { "Copied \($0)" }, noText: "No text", failed: "Failed",
                        clipboardMayHaveChanged: "Clipboard changed",
                        engine: { _ in engineName }, reason: { $0 == nil ? nil : shown })
                    let presenter = CaptureRecogniseTextPresenter(recognise: { _ in
                        TextRecognitionResult(text: "sample text", characterCount: 11, engine: engine,
                                              isEmpty: false, fallbackReason: reason)
                    }, pasteboard: I1268CapturePasteboard(), strings: strings, announce: { _ in })
                    if table { presenter.recogniseTable = { _, _ in } }
                    await presenter.present(png: Data([1]), visibleFrame: visible).value
                    try #require(presenter.overlay.noticeView).onOpen?()
                    let panel = try #require(presenter.overlay.panelView, "\(label)")
                    #expect(panel.recogniseTableButton.isHidden == !table, "\(label)")
                    #expect(panel.reasonLabel.isHidden == (shown == nil), "\(label)")
                    for copied in [false, true] {
                        if copied {
                            panel.copyButton.performClick(nil)
                            presenter.overlay.layoutSubtreeIfNeeded()
                        }
                        let step = "\(label) copied=\(copied)"
                        let measured = panel.verticalLayout(at: 380).height
                        #expect(panel.scrollView.frame.height == 150, "\(step): editor keeps 150 pt")
                        #expect(panel.frame.size == NSSize(width: 380, height: measured), "\(step): measured panel")
                        if shown != nil { #expect(measured == 268, "\(step): reason panel is 268 pt") }
                        else { #expect(measured == 242, "\(step): no-reason panel is 242 pt") }
                        #expect(presenter.overlay.bounds.insetBy(dx: 20, dy: 20) == panel.frame,
                                "\(step): 20 pt inside the Capture window")
                        let onScreen = presenter.panel.convertToScreen(panel.convert(panel.bounds, to: nil))
                        #expect(onScreen.maxX == visible.maxX - 20, "\(step): trailing inset")
                        #expect(onScreen.minY == visible.minY + 20, "\(step): bottom inset")
                        #expect(visible.contains(onScreen), "\(step): on the screen")
                        #expect(presenter.panel.frame.size == NSSize(width: 420, height: measured + 40), "\(step)")
                    }
                    presenter.dismiss()
                }
            }
        }
    }
}
