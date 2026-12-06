import AppKit
import Testing

// #878 WI-1: the Capture Bar of state 37 (`design/prototypes/picsee-browser/states/capture-bar.html`, owner
// 2026-11-24 variant A): every button icon-only, its name and shortcut in the tooltip, 截图并识别表格 after
// 截图并识别文字. Geometry from the page's CSS: padding 4, gap 2, grip and collapse 32×32 (.icon-only), every
// .action 34×32, the separator 1 px with 2 px margins: 4 + 32 + 5 × 34 + 5 + 34 + 32 + 8 × 2 + 4 = 297 × 40.
// #1012 adds the 「…」 button (34, after a 2 gap) at the right end: 297 + 36 = 333 × 40 (owner 「Accept ~333 pt」).

@MainActor private func bar878(_ catalog: [String: String], shortcuts: [String: String] = [:]) -> CaptureBarView {
    CaptureBarView(localize: { catalog[$0] ?? $0 }, captureAction: {}, recognizeAction: {}, tableAction: {},
                   collapseAction: {}, madoAction: {}, shortcuts: shortcuts)
}

@MainActor private func button878(_ id: String, in bar: CaptureBarView) throws -> NSButton {
    try #require(bar.subviews.first { $0.accessibilityIdentifier() == id } as? NSButton, "no \(id)")
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue878BarIsIconOnlyInStateThirtySevensOrderAndSize(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let bar = bar878(catalog)
    #expect(bar.frame.size == CGSize(width: 333, height: 40))  // #1012: was 297
    let ordered = bar.subviews.sorted { $0.frame.minX < $1.frame.minX }.map { $0.accessibilityIdentifier() }
        .filter { !$0.isEmpty }
    #expect(ordered == ["capture.grip", "capture.region", "capture.window", "capture.screen", "capture.text",
                        "capture.table", "capture.mado", "capture.collapse", "capture.more"])
    // capture-bar.html:111-117 aria-label: the full name of each action.
    let names: [(String, String, CGFloat)] = [
        ("capture.region", "Region Capture", 38), ("capture.window", "Window Capture", 74),
        ("capture.screen", "Full Screen Capture", 110), ("capture.text", "Capture and Recognise Text", 146),
        ("capture.table", "Capture and Recognise Table", 182), ("capture.mado", "Open Mado", 225)
    ]
    for (id, key, x) in names {
        let button = try button878(id, in: bar)
        let name = try #require(catalog[key], "catalogue has no \(locale) \(key)")
        #expect(button.title.isEmpty, "\(id) shows no text label")
        #expect(button.imagePosition == .imageOnly)
        #expect(button.image != nil)
        #expect(button.frame == NSRect(x: x, y: 4, width: 34, height: 32), "\(id)")
        #expect(button.accessibilityLabel() == name)
        #expect(button.toolTip == name)
    }
    let collapse = try button878("capture.collapse", in: bar)
    #expect(collapse.frame == NSRect(x: 261, y: 4, width: 32, height: 32))
    #expect(try #require(bar.subviews.first { $0.accessibilityIdentifier() == "capture.grip" }).frame
            == NSRect(x: 4, y: 4, width: 32, height: 32))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878TooltipsCarryNameAndShortcutInBothLanguages() throws {
    let shortcuts = ["capture.region": "⌃⌥1", "capture.window": "⌃⌥2", "capture.screen": "⌃⌥3",
                     "capture.text": "⌃⌥4", "capture.table": "⌃⌥5"]
    // capture-bar.html:111-115 title="区域截图 ⌃⇧⌘1" … "截图并识别表格 ⌃⌥5" (the ⌃⌥ defaults since #717).
    let zh = bar878(try captureCatalog("zh-Hans"), shortcuts: shortcuts)
    #expect(try button878("capture.region", in: zh).toolTip == "区域截图 ⌃⌥1")
    #expect(try button878("capture.text", in: zh).toolTip == "截图并识别文字 ⌃⌥4")
    #expect(try button878("capture.table", in: zh).toolTip == "截图并识别表格 ⌃⌥5")
    #expect(try button878("capture.mado", in: zh).toolTip == "打开 Mado")
    #expect(try button878("capture.collapse", in: zh).toolTip == "收起到菜单栏")
    let en = bar878(try captureCatalog("en"), shortcuts: shortcuts)
    #expect(try button878("capture.table", in: en).toolTip == "Capture and Recognise Table ⌃⌥5")
    // A rebind relabels the table tooltip; a cleared shortcut leaves the name alone.
    en.setShortcuts(["capture.table": "⌃⌥T"])
    #expect(try button878("capture.table", in: en).toolTip == "Capture and Recognise Table ⌃⌥T")
    en.setShortcuts([:])
    #expect(try button878("capture.table", in: en).toolTip == "Capture and Recognise Table")
    #expect(try button878("capture.table", in: en).accessibilityLabel() == "Capture and Recognise Table")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue878TableButtonIsEnabledOnlyWithItsActionAndRoutesOnlyToIt() throws {
    let without = CaptureBarView(captureAction: {}, recognizeAction: {})
    #expect(!(try button878("capture.table", in: without)).isEnabled)
    var calls: [String] = []
    let bar = CaptureBarView(captureAction: { calls.append("screen") }, regionAction: { calls.append("region") },
                             windowAction: { calls.append("window") }, recognizeAction: { calls.append("text") },
                             tableAction: { calls.append("table") })
    let table = try button878("capture.table", in: bar)
    #expect(table.isEnabled)
    table.performClick(nil)
    try button878("capture.text", in: bar).performClick(nil)
    table.performClick(nil)
    #expect(calls == ["table", "text", "table"])
}
