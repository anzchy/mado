import AppKit
import Foundation
import Testing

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
                                let measure = layoutLabelMeasure(field.stringValue, font: try #require(field.font), frame: field.frame.size)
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
