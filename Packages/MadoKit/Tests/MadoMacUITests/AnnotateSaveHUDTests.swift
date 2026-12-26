import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #1222 (P7-11, EDIT-08, EDIT-07; spec #1218): page 39's 存储 Result HUD (`?hud=saved`, `&name=long|short`,
// `?window=small`, `?transparency=reduced`, `?contrast=more`) and 存储's busy look (`?busy=save`), light and dark.
// Oracle: design/prototypes/picsee-browser/states/annotate.html (sha256 9b2c8e84…), CSS lines 140–184 and the feedback()
// script's middle-ellipsis rule, read through PinnedDesign. Matrix .claude/tdd-guardian/tests-20261225-i1222.md (H1–H16,
// B1). Strings are the package's own (English); the App tests measure both catalog languages.

private typealias CSSColor = PinnedDesign.Color

/// The design's three names (annotate.html feedback(): default, `name=short`, `name=long`).
private let defaultName = "DSC_0342-annotated.jpg"
private let shortName = "a-annotated.png"
private let longName = "2026-12-24 京都伏见稻荷大社 千本鸟居 清晨长曝光 第三组 DSC_0342-annotated.jpg"

@MainActor private final class SaveHUDHost {
    final class Backdrop: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                DesignColor.canvasBackground.nsColor.setFill()
                bounds.fill()
            }
        }
    }
    /// Records the clicks that reach it.
    final class Below: NSView {
        var downs = 0
        override func mouseDown(with event: NSEvent) { downs += 1 }
    }
    let container: Backdrop
    let below = Below()
    let window: NSWindow
    var options = AnnotateDisplayOptions()
    var announced: [String] = []
    var revealed = 0
    var holds: [Bool] = []

    init(size: CGSize = CGSize(width: 1280, height: 800), dark: Bool = false) {
        _ = NSApplication.shared
        container = Backdrop(frame: NSRect(origin: .zero, size: size))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        below.frame = container.bounds
        below.autoresizingMask = [.width, .height]
        container.addSubview(below)
    }

    func hud(_ name: String = defaultName, title: String = "Saved as",
             placement: AnnotateResultHUD.Placement = .annotate) -> AnnotateResultHUD {
        let hud = AnnotateResultHUD(kind: .saved, title: title, fileName: name)
        hud.placement = placement
        hud.displayOptions = { [weak self] in self?.options ?? AnnotateDisplayOptions() }
        hud.announce = { [weak self] in self?.announced.append($0) }
        hud.onReveal = { [weak self] in self?.revealed += 1 }
        hud.onHoldChange = { [weak self] in self?.holds.append($0) }
        container.addSubview(hud)
        hud.present(animated: false)
        container.layoutSubtreeIfNeeded()
        return hud
    }

    func close() { window.close() }

    func render() throws -> NSBitmapImageRep {
        let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        rep.setProperty(.colorSyncProfileData, withValue: NSColorSpace.sRGB.iccProfileData)
        container.cacheDisplay(in: container.bounds, to: rep)
        return rep
    }

    func pixel(_ rep: NSBitmapImageRep, _ point: CGPoint) -> [Double] {
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        return srgbPixel(rep, Int(point.x * scale), Int(point.y * scale))
    }

    /// A view's frame in the container's top-left points, as drawn.
    func frame(_ view: NSView) -> CGRect { container.convert(view.bounds, from: view) }

    func post() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// A pointer event at a top-left container point.
    func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        let location = container.convert(point, to: nil)
        if type == .mouseExited || type == .mouseEntered {
            return try #require(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        return try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }
}

private func near(_ a: [Double], _ b: [Double], _ tolerance: Double = 2) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance }
}
private func rgb(_ c: CSSColor) -> [Double] { [c.red * 255, c.green * 255, c.blue * 255] }
private func mix(_ a: CSSColor, over b: [Double]) -> [Double] {
    (0..<3).map { rgb(a)[$0] * a.alpha + b[$0] * (1 - a.alpha) }
}
private func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
}
/// annotate.html feedback(): `tail = max(ceil(n/2), min(n-2, 16)); head = n - tail`, in Characters.
private func designSplit(_ name: String, _ n: Int) -> String {
    let chars = Array(name)
    let tail = max(Int((Double(n) / 2).rounded(.up)), min(n - 2, 16)), head = n - tail
    return String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
}
/// r1b Q3: page 39's `.btn` width for `text`: the text, `padding: 0 12px` both sides and `border: 1px` both sides (its
/// width is auto, so box-sizing does not change it), read from the pinned CSS.
private func cssButtonWidth(_ text: String) throws -> CGFloat {
    let page = try PinnedDesign.page("annotate")
    let padding = try #require(Double(try page.exactDeclaration(".btn", "padding").split(separator: " ").last?
        .replacingOccurrences(of: "px", with: "") ?? ""))
    let border = try #require(Double(try page.exactDeclaration(".btn", "border").split(separator: " ").first?
        .replacingOccurrences(of: "px", with: "") ?? ""))
    return textWidth(text, .systemFont(ofSize: 12)) + 2 * CGFloat(padding) + 2 * CGFloat(border)
}
private func weight(_ font: NSFont?) -> CGFloat? {
    (font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
}

private struct SaveOracle {
    let panel: CSSColor, text: CSSColor, background: CSSColor, border: CSSColor, controlBorder: CSSColor
    init(dark: Bool) throws {
        let page = try PinnedDesign.page("annotate", appearance: dark ? "dark" : "light")
        panel = try page.color(":root", "--color-panel", viewport: 1280)
        text = try page.color(":root", "--color-text", viewport: 1280)
        background = try page.color(":root", "--color-bg", viewport: 1280)
        border = try page.color(":root", "--color-border", viewport: 1280)
        controlBorder = try page.color(":root", "--color-control-border", viewport: 1280)
    }
}

/// The parts of a saved HUD, required.
@MainActor private struct Parts {
    let check: NSView, title: NSTextField, name: NSTextField, button: NSButton
    init(_ hud: AnnotateResultHUD) throws {
        check = try #require(hud.subviews.first { $0.identifier?.rawValue == "annotate.hud.check" }, "✓")
        title = try #require(hud.titleField, "title")
        name = try #require(hud.nameField, "the file name")
        button = try #require(hud.finderButton, "在访达中显示")
    }
}

@Suite(.serialized) @MainActor struct Issue1222SaveHUDTests {

    /// H1: the rules the native 存储 HUD is built from (annotate.html:166–184, header note). A design change fails here.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDRulesMatchPinnedCSS() throws {
        let page = try PinnedDesign.page("annotate")
        #expect(try page.exactDeclaration(".result-hud", "min-width") == "148px")
        #expect(try page.exactDeclaration(".result-hud", "max-width") == "360px")
        #expect(try page.exactDeclaration(".result-hud", "padding") == "20px 24px 16px")
        #expect(try page.exactDeclaration(".result-hud", "gap") == "8px")
        #expect(try page.exactDeclaration(".result-hud", "width") == "fit-content")
        #expect(try page.exactDeclaration(".result-hud .hud-name", "font-size") == "var(--font-size-ui-sm)")
        #expect(try page.exactDeclaration(".result-hud .hud-name", "font-weight") == "400")
        #expect(try page.exactDeclaration(".result-hud .hud-name", "white-space") == "nowrap")
        #expect(try page.exactDeclaration(".result-hud .hud-finder", "margin-top") == "4px")
        #expect(try page.exactDeclaration(".result-hud .hud-finder", "font-weight") == "400")
        #expect(try page.exactDeclaration(".btn", "height") == "24px")
        #expect(try page.exactDeclaration(".btn", "padding") == "0 12px")
        #expect(try page.exactDeclaration(".btn", "border") == "1px solid var(--color-border)")
        #expect(try page.exactDeclaration(".btn", "font-size") == "var(--font-size-ui-sm)")
        #expect(try page.exactDeclaration("html[data-contrast=\"more\"] .btn:not(.primary)", "border-color")
                == "var(--color-control-border)")
        #expect(try page.exactDeclaration(":root", "--font-size-ui-sm") == "12px")
        #expect(try page.exactDeclaration(":root", "--font-size-ui-lg") == "14px")
        #expect(AnnotateResultHUD.Kind.saved.lifetime == 3, "header note: the 存储 HUD stays 3 s")
        #expect(AnnotateResultHUD.Kind.copied.lifetime == 1.2)
        #expect(AnnotateResultHUD.maxWidth == 360 && AnnotateResultHUD.side == 148)
    }

    /// H2, H3: the default name at 1280×800, light and dark: width fits the content between 148 and 360; padding 20 24
    /// 16; gap 8 (and 4 more above the button); centred in the window minus the strip's 64 pt with 16 pt margins; the
    /// parts' fonts and colours.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDLayoutAndParts() throws {
        for dark in [false, true] {
            let oracle = try SaveOracle(dark: dark)
            let host = SaveHUDHost(dark: dark)
            defer { host.close() }
            let hud = host.hud()
            let parts = try Parts(hud)
            let frame = host.frame(hud)
            let check = host.frame(parts.check), title = host.frame(parts.title)
            let name = host.frame(parts.name), button = host.frame(parts.button)
            // Content: ✓, title, name, button; width = the widest + 24 + 24, within 148…360.
            let widest = [check.width, title.width, name.width, button.width].max()!
            #expect(frame.width >= 148 && frame.width <= 360, "dark=\(dark) \(frame)")
            #expect(abs(frame.width - max(148, widest + 48)) <= 1, "dark=\(dark) width \(frame.width) vs widest \(widest)")
            #expect(name.width >= textWidth(defaultName, try #require(parts.name.font)), "the default name is whole")
            #expect(parts.name.stringValue == defaultName)
            // Padding and gaps.
            #expect(abs(check.minY - frame.minY - 20) <= 0.5, "top padding \(check.minY - frame.minY)")
            #expect(abs(frame.maxY - button.maxY - 16) <= 0.5, "bottom padding \(frame.maxY - button.maxY)")
            #expect(abs(title.minY - check.maxY - 8) <= 0.5 && abs(name.minY - title.maxY - 8) <= 0.5)
            #expect(abs(button.minY - name.maxY - 12) <= 0.5, "gap 8 + margin-top 4: \(button.minY - name.maxY)")
            for part in [check, title, name, button] {
                #expect(abs(part.midX - frame.midX) <= 0.5, "centred: \(part) in \(frame)")
                #expect(part.minX - frame.minX >= 24 - 0.5 || part.width < frame.width - 48, "side padding")
            }
            // Centred in x 16…1200, y 16…784.
            #expect(abs(frame.midX - 608) <= 0.5 && abs(frame.midY - 400) <= 0.5, "dark=\(dark) \(frame)")
            // Parts.
            #expect(check.size == CGSize(width: 44, height: 44))
            #expect(parts.title.stringValue == "Saved as" && parts.title.font?.pointSize == 14)
            #expect(weight(parts.title.font) == NSFont.Weight.medium.rawValue)
            #expect(parts.name.font?.pointSize == 12 && weight(parts.name.font) == NSFont.Weight.regular.rawValue)
            #expect(parts.name.maximumNumberOfLines == 1)
            #expect(parts.button.title == "Show in Finder")
            #expect(button.height == 24, "\(button)")
            let buttonFont = try #require(parts.button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(buttonFont.pointSize == 12 && weight(buttonFont) == NSFont.Weight.regular.rawValue)
            #expect(button.width >= textWidth("Show in Finder", buttonFont) + 24, "padding 0 12: \(button.width)")
            // r1b Q3: as wide as the page's .btn with its 1 px border.
            #expect(abs(button.width - (try cssButtonWidth("Show in Finder"))) <= 0.5, "padding + border: \(button.width)")
            // Rendered in --color-text: the ✓ corner and the title colour.
            var resolved: [Double] = []
            hud.effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = parts.name.textColor!.usingColorSpace(.sRGB)!
                resolved = [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
            }
            #expect(near(resolved, rgb(oracle.text), 1), "dark=\(dark) name colour \(resolved)")
            let rep = try host.render()
            let s = 44.0 / 24
            let corner = CGPoint(x: check.minX + 9.5 * s, y: check.minY + 16.5 * s)
            #expect(near(host.pixel(rep, corner), rgb(oracle.text), 40), "dark=\(dark) ✓ \(host.pixel(rep, corner))")
            // The button's rest look: --color-bg inside, a --color-border edge.
            let inside = CGPoint(x: button.minX + 4, y: button.minY + 3)
            #expect(near(host.pixel(rep, inside), rgb(oracle.background), 6), "dark=\(dark) button fill \(host.pixel(rep, inside))")
        }
    }

    /// H4: `name=short`: 148 wide, not narrower. The design's 148 holds 「在访达中显示」 (72 pt + the button's 24 + its
    /// 2 border); the package's English “Show in Finder” is wider, so there the button and the 24 pt sides set the width,
    /// as in CSS. Both widths come from the pinned CSS (r1b Q3), not from the rendered button.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDShortNameKeepsMinWidth() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let hud = host.hud(shortName)
        let english = try cssButtonWidth("Show in Finder")
        #expect(abs(host.frame(hud).width - max(148, english + 48)) <= 0.5, "\(host.frame(hud)) vs \(english)")
        #expect(try Parts(hud).name.stringValue == shortName)
        let chinese = AnnotateResultHUD(kind: .saved, title: "已存储为", fileName: shortName, finderTitle: "在访达中显示")
        host.container.addSubview(chinese)
        chinese.present(animated: false)
        #expect(try max(148, cssButtonWidth("在访达中显示") + 48) == 148, "the design's 148 holds the Chinese button")
        #expect(host.frame(chinese).width == 148, "the design's case: \(host.frame(chinese))")
        chinese.removeFromSuperview()
    }

    /// H5: `name=long`: at most 360 wide; the middle is left out, the end (-annotated and the extension) at least as
    /// long as the start; the shown text fits; the full name is the tooltip and in the accessible name and the one
    /// announcement.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDLongNameMiddleEllipsis() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let hud = host.hud(longName)
        let parts = try Parts(hud)
        let frame = host.frame(hud)
        #expect(frame.width == 360, "\(frame)")
        let shown = parts.name.stringValue
        let pieces = shown.components(separatedBy: "…")
        try #require(pieces.count == 2, "one ellipsis in \(shown)")
        #expect(longName.hasPrefix(pieces[0]) && longName.hasSuffix(pieces[1]), "\(shown)")
        #expect(pieces[1].count >= pieces[0].count, "the end is at least as long as the start: \(shown)")
        #expect(pieces[1].hasSuffix("-annotated.jpg"))
        let font = try #require(parts.name.font)
        #expect(textWidth(shown, font) <= host.frame(parts.name).width, "fits: \(textWidth(shown, font)) vs \(host.frame(parts.name).width)")
        #expect(host.frame(parts.name).width <= 360 - 48 + 0.5)
        // Measured with the field's own font and the width the 360 HUD leaves (gap 7): one more character does not fit.
        let pieces2 = shown.components(separatedBy: "…")
        let next = designSplit(longName, pieces2[0].count + pieces2[1].count + 1)
        #expect(textWidth(next, font) > 360 - 48, "\(next) would also fit in 312 pt")
        #expect(shown == designSplit(longName, pieces2[0].count + pieces2[1].count))
        #expect(parts.name.toolTip == longName)
        #expect(hud.accessibilityLabel() == "Saved as \(longName)")
        #expect(host.announced == ["Saved as \(longName)"])
        hud.present(animated: false)
        #expect(host.announced.count == 1, "once per HUD")
        // The button and the title are whole.
        #expect(parts.title.stringValue == "Saved as" && parts.button.title == "Show in Finder")
    }

    /// H6: the middle-ellipsis rule (annotate.html feedback()): fits, keeps the most characters, tail ≥ head; a name
    /// that fits is unchanged.
    @Test(.timeLimit(.minutes(2))) func issue1222MiddleEllipsisRule() throws {
        let font = NSFont.systemFont(ofSize: 12)
        #expect(AnnotateResultHUD.middleTruncated(defaultName, font: font, width: 400) == defaultName)
        for width in [60.0, 120, 200, 312] as [CGFloat] {
            let shown = AnnotateResultHUD.middleTruncated(longName, font: font, width: width)
            let pieces = shown.components(separatedBy: "…")
            try #require(pieces.count == 2, "\(width): \(shown)")
            #expect(textWidth(shown, font) <= width, "\(width): \(shown) is \(textWidth(shown, font))")
            #expect(longName.hasPrefix(pieces[0]) && longName.hasSuffix(pieces[1]))
            #expect(pieces[1].count >= pieces[0].count, "\(width): \(shown)")
            // The design's split for the kept length n (annotate.html:358), exactly; a contiguous start and end.
            #expect(shown == designSplit(longName, pieces[0].count + pieces[1].count), "\(width): \(shown)")
            // Maximal: the design's next length (one more character kept) does not fit.
            let next = designSplit(longName, pieces[0].count + pieces[1].count + 1)
            #expect(textWidth(next, font) > width, "\(width): \(next) would also fit")
        }
    }

    /// H7: the smallest windows: never over the strip, never clipped, the button whole.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDSmallWindows() throws {
        for size in [CGSize(width: 440, height: 360), CGSize(width: 300, height: 220), CGSize(width: 238, height: 168)] {
            let host = SaveHUDHost(size: size)
            defer { host.close() }
            let hud = host.hud(longName)
            let frame = host.frame(hud), strip = AnnotateStripView.frame(in: size)
            let button = host.frame(try Parts(hud).button)
            #expect(!frame.intersects(strip), "\(size): \(frame) vs strip \(strip)")
            #expect(frame.maxX <= size.width - 64 + 0.5, "\(size): left of the strip's 64 pt")
            #expect(frame.minX >= 0 && frame.minY >= 0 && frame.maxY <= size.height, "\(size): not clipped \(frame)")
            #expect(frame.contains(button) && button.width >= textWidth("Show in Finder", .systemFont(ofSize: 12)) + 24,
                    "\(size): the button is whole \(button)")
            #expect(frame.width >= 148)
            if size.width - 96 >= 148 { #expect(frame.width <= size.width - 96 + 0.5, "\(size): \(frame.width)") }
        }
        // AnnotateResultHUD.frame for the 存储 size: the same rule without a view.
        let placed = AnnotateResultHUD.frame(in: CGSize(width: 1280, height: 800), content: CGSize(width: 200, height: 180),
                                             placement: .annotate)
        #expect(placed == CGRect(x: 508, y: 310, width: 200, height: 180), "\(placed)")
    }

    /// H8, H9: on the viewer the HUD centres in the window with 16 pt margins (no strip); it docks again on resize.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDViewerPlacementAndResize() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let viewer = host.hud(placement: .viewer)
        #expect(abs(host.frame(viewer).midX - 640) <= 0.5 && abs(host.frame(viewer).midY - 400) <= 0.5, "\(host.frame(viewer))")
        #expect(AnnotateResultHUD.frame(in: CGSize(width: 1280, height: 800), content: CGSize(width: 200, height: 180),
                                        placement: .viewer) == CGRect(x: 540, y: 310, width: 200, height: 180))
        viewer.removeFromSuperview()
        let hud = host.hud()
        host.window.setContentSize(NSSize(width: 1000, height: 600))
        host.container.layoutSubtreeIfNeeded()
        #expect(abs(host.frame(hud).midX - 468) <= 0.5 && abs(host.frame(hud).midY - 300) <= 0.5, "\(host.frame(hud))")
    }

    /// H17 (r1b, M1): on the viewer the HUD centres in the area the image is shown in (beside the sidebar and the
    /// Inspector), with 16 pt margins inside it, fits that area's width, and docks again when the area changes.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDCentresInTheImageArea() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let hud = host.hud(longName, placement: .viewer)
        let wide = CGRect(x: 220, y: 0, width: 760, height: 800)
        hud.imageArea = wide
        var frame = host.frame(hud)
        #expect(abs(frame.midX - wide.midX) <= 0.5 && abs(frame.midY - wide.midY) <= 0.5, "beside a sidebar: \(frame)")
        #expect(frame.width == 360, "the long name still reaches max-width: \(frame)")
        let narrow = CGRect(x: 220, y: 40, width: 300, height: 600)
        hud.imageArea = narrow
        frame = host.frame(hud)
        #expect(abs(frame.midX - narrow.midX) <= 0.5 && abs(frame.midY - narrow.midY) <= 0.5, "\(frame)")
        #expect(frame.minX >= narrow.minX + 16 - 0.5 && frame.maxX <= narrow.maxX - 16 + 0.5, "inside with margins: \(frame)")
        #expect(host.frame(try Parts(hud).button).width >= (try cssButtonWidth("Show in Finder")) - 0.5, "the button whole")
        hud.imageArea = nil
        frame = host.frame(hud)
        #expect(abs(frame.midX - 640) <= 0.5 && abs(frame.midY - 400) <= 0.5, "no area: the whole window: \(frame)")
        // The window's resize keeps the area the App gave.
        hud.imageArea = wide
        host.window.setContentSize(NSSize(width: 1200, height: 800))
        host.container.layoutSubtreeIfNeeded()
        #expect(abs(host.frame(hud).midX - wide.midX) <= 0.5, "\(host.frame(hud))")
    }

    /// H10, S28: reduced transparency and increased contrast as for the copied HUD; under contrast the button's border is
    /// --color-control-border; switching back follows.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDDisplayOptions() throws {
        for dark in [false, true] {
            let oracle = try SaveOracle(dark: dark)
            let host = SaveHUDHost(dark: dark)
            defer { host.close() }
            let hud = host.hud()
            let button = host.frame(try Parts(hud).button)
            let edge = CGPoint(x: button.minX + 0.5, y: button.midY)
            let restEdge = host.pixel(try host.render(), edge)
            #expect(hud.showsBlur && abs(hud.tintAlpha - 0.72) < 0.001)
            host.options = AnnotateDisplayOptions(reduceTransparency: true)
            host.post()
            #expect(!hud.showsBlur && hud.tintAlpha == 1 && hud.borderWidth == 0)
            let inside = CGPoint(x: host.frame(hud).minX + 6, y: host.frame(hud).midY)
            #expect(near(host.pixel(try host.render(), inside), rgb(oracle.panel)), "dark=\(dark) opaque")
            host.options = AnnotateDisplayOptions(increaseContrast: true)
            host.post()
            #expect(!hud.showsBlur && hud.tintAlpha == 1 && hud.borderWidth == 1)
            let rep = try host.render()
            let expected = mix(oracle.controlBorder, over: rgb(oracle.background))
            #expect(near(host.pixel(rep, edge), expected, 30), "dark=\(dark) button border \(host.pixel(rep, edge)) vs \(expected)")
            #expect(!near(restEdge, expected, 30), "dark=\(dark): the rest border is not the contrast one \(restEdge)")
            host.options = AnnotateDisplayOptions()
            host.post()
            #expect(near(host.pixel(try host.render(), edge), restEdge, 3), "back to the rest border")
        }
    }

    /// H11, H15: the HUD takes pointer events over its frame (OQ-3); a click beside the button reaches nothing below;
    /// the button reveals.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDTakesClicks() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let hud = host.hud()
        let parts = try Parts(hud)
        let frame = host.frame(hud)
        let beside = CGPoint(x: frame.minX + 6, y: frame.minY + 6)
        let hit = host.container.hitTest(host.container.convert(beside, to: host.container.superview))
        #expect(hit === hud, "beside the button: \(String(describing: hit))")
        let onButton = CGPoint(x: host.frame(parts.button).midX, y: host.frame(parts.button).midY)
        #expect(host.container.hitTest(host.container.convert(onButton, to: host.container.superview)) === parts.button)
        hud.mouseDown(with: try host.event(.leftMouseDown, at: beside))
        #expect(host.below.downs == 0, "a click beside the button draws nothing below")
        parts.button.performClick(nil)
        #expect(host.revealed == 1)
        // The copied HUD keeps pointer-events: none.
        let copied = AnnotateResultHUD(kind: .copied, title: "Copied")
        host.container.addSubview(copied)
        #expect(copied.hitTest(NSPoint(x: 10, y: 10)) == nil && copied.frame.size == CGSize(width: 148, height: 148))
    }

    /// H12: showing never moves the focus; the button is the HUD's only view that takes it.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDFocus() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        host.container.addSubview(field)
        #expect(host.window.makeFirstResponder(field))
        let responder = host.window.firstResponder
        let hud = host.hud()
        #expect(host.window.firstResponder === responder, "showing does not move the focus")
        let parts = try Parts(hud)
        #expect(!hud.acceptsFirstResponder)
        #expect(parts.button.acceptsFirstResponder && parts.button.canBecomeKeyView)
        func focusable(_ view: NSView) -> [NSView] {
            (view.acceptsFirstResponder ? [view] : []) + view.subviews.flatMap(focusable)
        }
        #expect(focusable(hud).count == 1 && focusable(hud).first === parts.button)
        #expect(hud.isAccessibilityElement() && parts.button.isAccessibilityElement())
        #expect(parts.button.accessibilityLabel() == "Show in Finder" || parts.button.title == "Show in Finder")
    }

    /// H13: only a real pointer move inside holds it; leaving releases it; an enter alone (a HUD shown under a resting
    /// pointer) does not.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDHoldByPointer() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let hud = host.hud()
        let frame = host.frame(hud)
        let centre = CGPoint(x: frame.minX + 8, y: frame.midY)
        #expect(!hud.isHeld, "not held when shown")
        hud.mouseEntered(with: try host.event(.mouseEntered, at: centre))
        #expect(!hud.isHeld && host.holds.isEmpty, "an enter alone does not hold it")
        hud.mouseMoved(with: try host.event(.mouseMoved, at: centre))
        #expect(hud.isHeld && host.holds == [true])
        hud.mouseMoved(with: try host.event(.mouseMoved, at: CGPoint(x: centre.x + 2, y: centre.y)))
        #expect(host.holds == [true], "reported once")
        hud.mouseExited(with: try host.event(.mouseExited, at: CGPoint(x: frame.minX - 4, y: frame.midY)))
        #expect(!hud.isHeld && host.holds == [true, false])
        // A move outside the frame does not hold it.
        hud.mouseMoved(with: try host.event(.mouseMoved, at: CGPoint(x: frame.minX - 4, y: frame.midY)))
        #expect(!hud.isHeld && host.holds == [true, false])
    }

    /// H14: the button's focus holds it; focus elsewhere releases it.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDHoldByFocus() throws {
        let host = SaveHUDHost()
        defer { host.close() }
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        host.container.addSubview(other)
        let hud = host.hud()
        let parts = try Parts(hud)
        #expect(host.window.makeFirstResponder(parts.button))
        #expect(hud.isHeld && host.holds == [true])
        #expect(host.window.makeFirstResponder(other))
        #expect(!hud.isHeld && host.holds == [true, false])
    }

    /// H13/H14 interleaved (gap 5): isHeld == pointer inside || button focused, in either order; reported once each way.
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDHoldSourcesInterleave() throws {
        for pointerFirst in [true, false] {
            let host = SaveHUDHost()
            defer { host.close() }
            let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
            host.container.addSubview(other)
            let hud = host.hud()
            let button = try Parts(hud).button
            let frame = host.frame(hud)
            let inside = CGPoint(x: frame.minX + 8, y: frame.midY), outside = CGPoint(x: frame.minX - 4, y: frame.midY)
            if pointerFirst {
                hud.mouseMoved(with: try host.event(.mouseMoved, at: inside))
                #expect(host.window.makeFirstResponder(button))
                hud.mouseExited(with: try host.event(.mouseExited, at: outside))
                #expect(hud.isHeld, "pointer left, focus still holds it")
                #expect(host.window.makeFirstResponder(other))
            } else {
                #expect(host.window.makeFirstResponder(button))
                hud.mouseMoved(with: try host.event(.mouseMoved, at: inside))
                #expect(host.window.makeFirstResponder(other))
                #expect(hud.isHeld, "focus left, the pointer still holds it")
                hud.mouseExited(with: try host.event(.mouseExited, at: outside))
            }
            #expect(!hud.isHeld && host.holds == [true, false], "pointerFirst=\(pointerFirst): \(host.holds)")
        }
    }

    /// Gap 9: a light/dark switch while shown is followed (title, name and ✓ in the new --color-text).
    @Test(.timeLimit(.minutes(2))) func issue1222SaveHUDFollowsAppearanceChange() throws {
        let dark = try SaveOracle(dark: true)
        let host = SaveHUDHost(dark: false)
        defer { host.close() }
        let hud = host.hud()
        let parts = try Parts(hud)
        _ = try host.render()
        host.container.appearance = NSAppearance(named: .darkAqua)
        host.container.layoutSubtreeIfNeeded()
        let rep = try host.render()
        let check = host.frame(parts.check)
        let s = 44.0 / 24
        let corner = CGPoint(x: check.minX + 9.5 * s, y: check.minY + 16.5 * s)
        #expect(near(host.pixel(rep, corner), rgb(dark.text), 40), "✓ after the switch \(host.pixel(rep, corner))")
        var resolved: [Double] = []
        hud.effectiveAppearance.performAsCurrentDrawingAppearance {
            let c = parts.name.textColor!.usingColorSpace(.sRGB)!
            resolved = [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
        }
        #expect(near(resolved, rgb(dark.text), 1), "name colour after the switch \(resolved)")
        let inside = CGPoint(x: host.frame(parts.button).minX + 4, y: host.frame(parts.button).minY + 3)
        #expect(near(host.pixel(rep, inside), rgb(dark.background), 6), "button fill after the switch")
    }

    /// B1: `?busy=save`: the spinner in 存储, named “Saving” (catalog 正在存储), every frame unchanged; 拷贝 at rest.
    @Test(.timeLimit(.minutes(2))) func issue1222BusySaveShowsSpinnerIn存储() throws {
        _ = NSApplication.shared
        let strip = AnnotateStripView(frame: .zero)
        let container = SaveHUDHost.Backdrop(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        container.addSubview(strip)
        func state(_ busy: AnnotateBusyAction?) -> AnnotateStripState {
            AnnotateStripState(tool: .rectangle, canUndo: true, canRedo: true, canSave: true, canCopy: true, busy: busy)
        }
        strip.update(state(nil))
        let frames = AnnotateStripItem.allCases.map { strip.button($0).frame }
        let save = try #require(strip.button(.save) as? AnnotateButton)
        let copy = try #require(strip.button(.copy) as? AnnotateButton)
        let rest = save.accessibilityLabel()
        strip.update(state(.save))
        let spinner = try #require(save.spinner, "busy shows a spinner in 存储")
        #expect(spinner.frame.size == CGSize(width: 12, height: 12))
        #expect(save.accessibilityLabel() == "Saving")
        #expect(copy.spinner == nil && save.isEnabled)
        #expect(AnnotateStripItem.allCases.map { strip.button($0).frame } == frames)
        strip.update(state(nil))
        #expect(save.spinner == nil && save.accessibilityLabel() == rest)
    }
}
