import AppKit
import Testing
@testable import MadoMacUI

// #1222 fix2 (P7-11, EDIT-08; spec #1218; device smoke 1225a): no text in the Result HUD loses a glyph pixel. Each text is
// rendered in the HUD at @1x and @2x and compared with the same text drawn with free room around it: the leftmost and
// rightmost ink columns must be the same. The free drawing is tried at every 1/16 pixel offset and the one whose ink
// matches the HUD's best is used, so the check does not depend on where in its frame the HUD draws the text.

@MainActor private final class InkHost {
    final class Flipped: NSView { override var isFlipped: Bool { true } }
    let container = Flipped(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    let window: NSWindow

    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 900, height: 500),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: .aqua)
    }
    func close() { window.close() }

    func add(_ hud: AnnotateResultHUD) -> AnnotateResultHUD {
        hud.placement = .viewer
        hud.displayOptions = { AnnotateDisplayOptions() }
        hud.announce = { _ in }
        container.addSubview(hud)
        hud.present(animated: false)
        container.layoutSubtreeIfNeeded()
        return hud
    }
    func frame(_ view: NSView) -> CGRect { container.convert(view.bounds, from: view) }
}

/// A bitmap of `view` at `scale` pixels per point.
@MainActor private func bitmap(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
        pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// Per column of the pixel box, the largest difference from `background` (0…255) over its rows.
@MainActor private func profile(_ rep: NSBitmapImageRep, columns: Range<Int>, rows: Range<Int>,
                                background: [Double]) -> [Double] {
    columns.map { x in
        rows.map { y in
            let p = srgbPixel(rep, x, y)
            return (0..<3).map { abs(p[$0] - background[$0]) }.max()!
        }.max()!
    }
}

/// The first and last column above the ink threshold.
private func inkSpan(_ profile: [Double]) -> ClosedRange<Int>? {
    let ink = profile.indices.filter { profile[$0] > 12 }
    guard let first = ink.first, let last = ink.last else { return nil }
    return first...last
}

private struct InkCheck {
    let hud: ClosedRange<Int>
    let free: ClosedRange<Int>
    /// The free drawing's text origin, in points from its left edge.
    let freeOrigin: CGFloat
    var same: Bool { hud.count == free.count }
}

/// `text`'s ink in `box` (container points) of the rendered container, against the same text drawn with free room.
@MainActor private func check(_ host: InkHost, box: CGRect, text: String, font: NSFont, scale: CGFloat) throws -> InkCheck {
    let rep = try bitmap(host.container, scale: scale)
    let columns = Int((box.minX * scale).rounded())..<Int((box.maxX * scale).rounded())
    let rows = Int((box.minY * scale).rounded())..<Int((box.maxY * scale).rounded())
    let background = srgbPixel(rep, columns.lowerBound, (rows.lowerBound + rows.upperBound) / 2)
    let shown = profile(rep, columns: columns, rows: rows, background: background)
    let hud = try #require(inkSpan(shown), "\(text): ink in the HUD")
    #expect(hud.lowerBound > 0 && hud.upperBound < shown.count - 1, "\(text): the box holds the ink with room around it")

    let fill = NSColor(srgbRed: background[0] / 255, green: background[1] / 255, blue: background[2] / 255, alpha: 1)
    let textSize = (text as NSString).size(withAttributes: [.font: font])
    var best: (score: Double, span: ClosedRange<Int>, origin: CGFloat)?
    for step in 0..<16 {
        let origin = CGPoint(x: 20 + CGFloat(step) / (16 * scale), y: 4)
        let free = FreeText(frame: NSRect(x: 0, y: 0, width: ceil(textSize.width) + 40, height: ceil(textSize.height) + 8),
                            text: text, font: font, fill: fill, origin: origin)
        free.appearance = NSAppearance(named: .aqua)
        let freeRep = try bitmap(free, scale: scale)
        let freeProfile = profile(freeRep, columns: 0..<freeRep.pixelsWide, rows: 0..<freeRep.pixelsHigh, background: background)
        guard let span = inkSpan(freeProfile) else { continue }
        // Line the two up at their first ink column and compare the column profiles.
        let length = max(hud.count, span.count)
        let score = (0..<length).reduce(0.0) { sum, i in
            let a = hud.lowerBound + i < shown.count ? shown[hud.lowerBound + i] : 0
            let b = span.lowerBound + i < freeProfile.count ? freeProfile[span.lowerBound + i] : 0
            return sum + abs(a - b)
        }
        if best == nil || score < best!.score { best = (score, span, origin.x) }
    }
    let found = try #require(best, "\(text): ink drawn freely")
    return InkCheck(hud: hud, free: found.span, freeOrigin: found.origin)
}

/// The text alone on the HUD's background, at a fractional origin.
private final class FreeText: NSView {
    let text: String, font: NSFont, fill: NSColor, origin: CGPoint
    init(frame: NSRect, text: String, font: NSFont, fill: NSColor, origin: CGPoint) {
        self.text = text; self.font = font; self.fill = fill; self.origin = origin
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fill.setFill()
            bounds.fill()
            (text as NSString).draw(at: origin, withAttributes: [.font: font,
                .foregroundColor: DesignColor.textPrimary.nsColor])
        }
    }
}

private let longName = "an-annotated-screenshot-of-the-settings-window-with-every-pane-open-and-long"
/// Names ending in g, f, W and 国, and one long enough to be shortened in the middle.
private let names = ["single-annotated.png", "lift-off-staff", "Staff", "WINDOW-VIEW-W", "WW", "地图-中华人民共和国", "国", longName]

/// The #672 time limit for the suite inside (added after green, without changing its recorded lines).
@Suite(.timeLimit(.minutes(2))) enum AnnotateSaveHUDInk {
@MainActor @Suite(.serialized) struct AnnotateSaveHUDInkTests {

    /// The written name: every glyph whole at @1x and @2x, centred within 0.5 pt, the width rule and the ellipsis kept;
    /// the names give both odd and even HUD widths.
    @Test func annotateSaveHUDNameKeepsEveryGlyphPixel() throws {
        let host = InkHost()
        defer { host.close() }
        var widths: Set<Int> = []
        for name in names {
            let hud = host.add(AnnotateResultHUD(kind: .saved, title: "Saved as", fileName: name))
            defer { hud.removeFromSuperview() }
            let field = try #require(hud.nameField), font = try #require(field.font)
            let shown = field.stringValue
            let hudFrame = host.frame(hud)
            widths.insert(Int(hudFrame.width) % 2)
            #expect(hudFrame.width >= 148 && hudFrame.width <= 360, "\(name): width rule \(hudFrame.width)")
            if name == longName {
                #expect(shown.contains("…") && shown.hasSuffix("long"), "\(name): shortened in the middle: \(shown)")
            } else {
                #expect(shown == name, "\(name): whole")
            }
            #expect(AnnotateResultHUD.measure(shown, font) <= hudFrame.width - 48, "\(name): fits the room")
            let frame = host.frame(field)
            let box = CGRect(x: hudFrame.minX + 4, y: frame.minY, width: hudFrame.width - 8, height: frame.height)
            for scale in [1, 2] as [CGFloat] {
                let ink = try check(host, box: box, text: shown, font: font, scale: scale)
                #expect(ink.same, "\(name) @\(Int(scale))x: HUD ink \(ink.hud.count) px wide, free \(ink.free.count)")
                if scale == 2 {
                    // The text's advance box centred in the HUD: the ink's centre less the glyphs' own offset from
                    // the advance centre (read from the free drawing); ink edges are whole pixels, so 0.25 pt on top.
                    let inkCentre = (box.minX * 2 + CGFloat(ink.hud.lowerBound + ink.hud.upperBound + 1) / 2) / 2
                    let advance = (shown as NSString).size(withAttributes: [.font: font]).width
                    let freeInkCentre = CGFloat(ink.free.lowerBound + ink.free.upperBound + 1) / 4 - ink.freeOrigin
                    let advanceCentre = inkCentre - (freeInkCentre - advance / 2)
                    #expect(abs(advanceCentre - hudFrame.midX) <= 0.75,
                            "\(name): centred: text centre \(advanceCentre), HUD \(hudFrame.midX)")
                }
            }
        }
        #expect(widths == [0, 1], "both odd and even HUD widths: \(widths)")
    }

    /// The title (「已存储为」 / "Saved as"), the button's title (both languages) and the copied HUD's title.
    @Test func annotateSaveHUDTitlesKeepEveryGlyphPixel() throws {
        let host = InkHost()
        defer { host.close() }
        for (title, finder) in [("Saved as", "Show in Finder"), ("已存储为", "在访达中显示")] {
            let hud = host.add(AnnotateResultHUD(kind: .saved, title: title, fileName: "single-annotated.png",
                                                 finderTitle: finder))
            defer { hud.removeFromSuperview() }
            let hudFrame = host.frame(hud)
            let label = host.frame(hud.label), button = host.frame(try #require(hud.finderButton))
            for scale in [1, 2] as [CGFloat] {
                let titleInk = try check(host, box: CGRect(x: hudFrame.minX + 4, y: label.minY, width: hudFrame.width - 8,
                                                           height: label.height),
                                         text: title, font: try #require(hud.label.font), scale: scale)
                #expect(titleInk.same, "\(title) @\(Int(scale))x: \(titleInk.hud.count) vs \(titleInk.free.count)")
                let buttonInk = try check(host, box: button.insetBy(dx: 3, dy: 3), text: finder,
                                          font: AnnotateResultHUD.buttonFont, scale: scale)
                #expect(buttonInk.same, "\(finder) @\(Int(scale))x: \(buttonInk.hud.count) vs \(buttonInk.free.count)")
            }
        }
        for title in ["Copied", "已拷贝"] {
            let hud = host.add(AnnotateResultHUD(kind: .copied, title: title))
            defer { hud.removeFromSuperview() }
            let label = host.frame(hud.label)
            for scale in [1, 2] as [CGFloat] {
                let ink = try check(host, box: label.insetBy(dx: 4, dy: 0), text: title,
                                    font: try #require(hud.label.font), scale: scale)
                #expect(ink.same, "\(title) @\(Int(scale))x: \(ink.hud.count) vs \(ink.free.count)")
            }
        }
    }
}
}
