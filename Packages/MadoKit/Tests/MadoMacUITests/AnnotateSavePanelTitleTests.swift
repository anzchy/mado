import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #1223 (P7-11, EDIT-08; spec #1218) WI-2: while the next save opens the save panel, 存储 reads 「存储…」/“Save…” in a
// 44 pt button (page 39 annotate.html, sha256 9b2c8e849804933348954575106316647b015f3379dca9acd40b75a1e8993faf, design
// tree cd8db4114f94426214e42e5e20db1d59a6ce4b59: `.text-button.opens-panel` :122, `.text-button` :118, `.is-busy` :141).
// Matrix .claude/tdd-guardian/tests-20261225-i1223.md, cases S1–S10. Frames are the strip document's top-left points.

@MainActor private final class TitleContainer: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            DesignColor.canvasBackground.nsColor.setFill()
            bounds.fill()
        }
    }
}

private func state(_ opensPanel: Bool, busy: AnnotateBusyAction? = nil, tool: AnnotateTool? = .rectangle,
                   canUndo: Bool = true, canSave: Bool = true) -> AnnotateStripState {
    AnnotateStripState(tool: tool, canUndo: canUndo, canRedo: false, canSave: canSave, canCopy: true, busy: busy,
                       saveOpensPanel: opensPanel)
}

/// The 12 base states S3 and S9 run over.
private let baseStates: [AnnotateStripState] = [nil, AnnotateTool.rectangle, .crop].flatMap { tool in
    [false, true].flatMap { undo in [false, true].map { save in state(false, tool: tool, canUndo: undo, canSave: save) } }
}

private func with(_ base: AnnotateStripState, opensPanel: Bool, busy: AnnotateBusyAction? = nil) -> AnnotateStripState {
    var s = base
    s.saveOpensPanel = opensPanel
    s.busy = busy
    return s
}

@MainActor private final class TitleHost {
    let strip = AnnotateStripView(frame: .zero)
    let container = TitleContainer(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
    let window: NSWindow
    var pointer: NSPoint?

    init(dark: Bool = false, _ initial: AnnotateStripState = state(false)) {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        container.addSubview(strip)
        strip.update(initial)
        for item in AnnotateStripItem.allCases {
            button(item).pointerLocation = { [weak self] in self?.pointer }
            button(item).windowNumberAtPoint = { [weak self] _ in self?.window.windowNumber ?? -1 }
        }
        container.layoutSubtreeIfNeeded()
    }
    func close() { window.close() }

    func button(_ item: AnnotateStripItem) -> AnnotateButton { strip.button(item) as! AnnotateButton }
    var save: AnnotateButton { button(.save) }
    func frames() -> [AnnotateStripItem: CGRect] {
        Dictionary(uniqueKeysWithValues: AnnotateStripItem.allCases.map { ($0, button($0).frame) })
    }

    struct Look: Equatable {
        let frame: CGRect, title: String, toolTip: String?, label: String?
        let frames: [AnnotateStripItem: CGRect]
    }
    var look: Look { Look(frame: save.frame, title: save.title, toolTip: save.toolTip, label: save.accessibilityLabel(),
                          frames: frames()) }

    func render(scale: CGFloat) throws -> NSBitmapImageRep {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(container.bounds.width * scale),
            pixelsHigh: Int(container.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = container.bounds.size
        container.cacheDisplay(in: container.bounds, to: rep)
        return rep
    }
    /// The pixel at `point` in the save button's own (unflipped-aware) points.
    func pixel(_ rep: NSBitmapImageRep, _ point: CGPoint, scale: CGFloat) -> [Double] {
        let p = save.convert(point, to: container)
        return srgbPixel(rep, Int(p.x * scale), Int(p.y * scale))
    }
    func hover(_ on: Bool) {
        pointer = on ? save.convert(NSPoint(x: save.bounds.midX, y: save.bounds.midY), to: nil) : nil
        save.refreshHover()
    }
}

private func near(_ a: [Double], _ b: [Double], _ tolerance: Double = 3) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance }
}

/// The text alone on the button's fill, at a fractional origin (as AnnotateSaveHUDInkTests).
@MainActor private final class FreeTitle: NSView {
    let title: NSAttributedString, fill: NSColor, origin: CGPoint
    init(frame: NSRect, title: NSAttributedString, fill: NSColor, origin: CGPoint) {
        self.title = title; self.fill = fill; self.origin = origin
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
        title.draw(at: origin)
    }
}

@MainActor private func bitmap(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
        pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// Per column, the largest difference from `background` over `rows`; the first and last column above the ink threshold.
@MainActor private func inkSpan(_ rep: NSBitmapImageRep, columns: Range<Int>, rows: Range<Int>,
                                background: [Double]) -> ClosedRange<Int>? {
    let ink = columns.filter { x in
        rows.contains { y in
            let p = srgbPixel(rep, x, y)
            return (0..<3).map { abs(p[$0] - background[$0]) }.max()! > 12
        }
    }
    guard let first = ink.first, let last = ink.last else { return nil }
    return first...last
}

@MainActor @Suite(.serialized) struct AnnotateSavePanelTitleTests {
    /// S1 (D1): `?panel=1` — 44×26, centred in the strip (2 pt further out each side), the strip still 48; light and dark.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleFrameFromPinnedCSS() throws {
        let page = try PinnedDesign.page("annotate")
        let width = try page.length(".text-button.opens-panel", "width", viewport: 1280)
        let height = try page.length(".text-button", "height", viewport: 1280)
        let margin = try page.edges(".text-button.opens-panel", "margin", viewport: 1280)
        let padding = try page.edges(".annotate-strip", "padding", viewport: 1280)
        let stripWidth = try page.length(".annotate-strip", "width", viewport: 1280)
        #expect(width == 44 && height == 26 && margin.left == -2 && margin.right == -2 && padding.left == 4)
        for dark in [false, true] {
            let host = TitleHost(dark: dark, state(true))
            defer { host.close() }
            let frame = host.save.frame
            #expect(frame.width == width && frame.height == height, "dark=\(dark): \(frame)")
            #expect(frame.minX == CGFloat(padding.left + margin.left), "dark=\(dark): \(frame)")
            #expect(frame.midX == host.strip.bounds.midX, "centred: \(frame.midX) vs \(host.strip.bounds.midX)")
            #expect(host.strip.frame.width == CGFloat(stripWidth))
            #expect(host.save.title == "Save…" && host.save.toolTip == "Save… ⌘S" && host.save.accessibilityLabel() == "Save…")
        }
    }

    /// S2 (D2): 「存储…」 and “Save…” whole at the unchanged 12 pt font, at least 2 pt free each side; light and dark, @1x
    /// and @2x. The ink matches the same title drawn with free room (best of 16 sub-pixel origins).
    @Test(.timeLimit(.minutes(3))) func annotateSavePanelTitleLabelInkIsWhole() throws {
        let page = try PinnedDesign.page("annotate")
        let fontSize = try page.length(".text-button", "font-size", viewport: 1280)
        for dark in [false, true] {
            let host = TitleHost(dark: dark, state(true))
            defer { host.close() }
            for title in ["Save…", "存储…"] {
                host.save.title = title
                let font = try #require(host.save.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                #expect(Double(font.pointSize) == fontSize, "\(title): \(font.pointSize) pt")
                #expect(host.save.frame.width == 44)
                for scale in [1, 2] as [CGFloat] {
                    let rep = try host.render(scale: scale)
                    let frame = host.save.convert(host.save.bounds, to: host.container)
                    let columns = Int((frame.minX * scale).rounded())..<Int((frame.maxX * scale).rounded())
                    let rows = Int(((frame.minY + 6) * scale).rounded())..<Int(((frame.maxY - 6) * scale).rounded())
                    let background = host.pixel(rep, CGPoint(x: host.save.bounds.midX, y: 2), scale: scale)
                    let shown = try #require(inkSpan(rep, columns: columns, rows: rows, background: background),
                                             "\(title) dark=\(dark) @\(Int(scale))x: ink")
                    let left = CGFloat(shown.lowerBound - columns.lowerBound) / scale
                    let right = CGFloat(columns.upperBound - 1 - shown.upperBound) / scale
                    #expect(left >= 2 && right >= 2, "\(title) dark=\(dark) @\(Int(scale))x: free \(left) / \(right) pt")
                    // The same title drawn with room around it.
                    let fill = NSColor(srgbRed: background[0] / 255, green: background[1] / 255,
                                       blue: background[2] / 255, alpha: 1)
                    let size = host.save.attributedTitle.size()
                    var widths: [Int] = []
                    for step in 0..<16 {
                        let free = FreeTitle(frame: NSRect(x: 0, y: 0, width: ceil(size.width) + 40, height: 26),
                                             title: host.save.attributedTitle, fill: fill,
                                             origin: CGPoint(x: 20 + CGFloat(step) / (16 * scale), y: (26 - size.height) / 2))
                        let freeRep = try bitmap(free, scale: scale)
                        if let span = inkSpan(freeRep, columns: 0..<freeRep.pixelsWide,
                                              rows: Int(6 * scale)..<Int(20 * scale), background: background) {
                            widths.append(span.count)
                        }
                    }
                    #expect(widths.contains(shown.count),
                            "\(title) dark=\(dark) @\(Int(scale))x: shown ink \(shown.count) px, free \(Set(widths))")
                }
            }
        }
    }

    /// S3 (D3): over 12 base states, toggling only `saveOpensPanel` moves nothing but the save button's x (4 → 2) and
    /// width (40 → 44).
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleOtherFramesUnchanged() {
        let host = TitleHost()
        defer { host.close() }
        for base in baseStates {
            host.strip.update(base)
            let before = host.frames()
            host.strip.update(with(base, opensPanel: true))
            let after = host.frames()
            for item in AnnotateStripItem.allCases where item != .save {
                #expect(after[item] == before[item], "\(item) in \(base)")
            }
            let rest = before[.save]!, panel = after[.save]!
            #expect(rest == CGRect(x: 4, y: 439, width: 40, height: 26), "\(base)")
            #expect(panel == CGRect(x: 2, y: rest.minY, width: 44, height: rest.height), "\(base)")
            #expect(host.strip.frame.width == 48)
            host.strip.update(base)
        }
    }

    /// S4 (D4): `?panel=1&busy=save` — the same ring, centred in the 44 pt frame; 「正在存储」/“Saving”.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleBusyRingCentred() throws {
        let reference = TitleHost(state(false, busy: .save))
        defer { reference.close() }
        let ringSize = try #require(reference.save.spinner).frame.size
        for dark in [false, true] {
            let host = TitleHost(dark: dark, state(true))
            defer { host.close() }
            host.strip.update(state(true, busy: .save))
            let spinner = try #require(host.save.spinner)
            #expect(spinner.frame.size == ringSize)
            #expect(spinner.frame.midX == host.save.bounds.midX && spinner.frame.midY == host.save.bounds.midY,
                    "dark=\(dark): \(spinner.frame) in \(host.save.bounds)")
            #expect(host.save.accessibilityLabel() == "Saving")
            #expect(host.save.frame == CGRect(x: 2, y: 439, width: 44, height: 26))
        }
    }

    /// S5 (D5): the default control is unchanged: 40×26 at x 4, “Save”.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleDefaultUnchanged() throws {
        let page = try PinnedDesign.page("annotate")
        let host = TitleHost(AnnotateStripState(tool: nil, canUndo: false, canRedo: false, canSave: true, canCopy: true))
        defer { host.close() }
        #expect(host.save.frame == CGRect(x: 4, y: 439, width: try page.lengthValue(try page.exactDeclaration(".text-button", "width"), viewport: 1280),
                                          height: try page.length(".text-button", "height", viewport: 1280)))
        #expect(host.save.title == "Save" && host.save.toolTip == "Save ⌘S" && host.save.accessibilityLabel() == "Save")
    }

    /// S6 (L12): the rest, hover and pressed fills cover the whole 44 pt frame (x 1 and x 42 match the fill above the
    /// label), and hover and pressed differ from rest; light and dark, @1x and @2x.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleFillsCoverTheWiderFrame() throws {
        for dark in [false, true] {
            let host = TitleHost(dark: dark, state(true))
            defer { host.close() }
            for scale in [1, 2] as [CGFloat] {
                func edges() throws -> (left: [Double], right: [Double], top: [Double]) {
                    let rep = try host.render(scale: scale)
                    return (host.pixel(rep, CGPoint(x: 1.25, y: 13), scale: scale),
                            host.pixel(rep, CGPoint(x: 42.25, y: 13), scale: scale),
                            host.pixel(rep, CGPoint(x: 22, y: 2.25), scale: scale))
                }
                let rest = try edges()
                host.hover(true)
                #expect(host.save.hovered)
                let hover = try edges()
                host.hover(false)
                host.save.isHighlighted = true
                let pressed = try edges()
                host.save.isHighlighted = false
                for (name, look) in [("rest", rest), ("hover", hover), ("pressed", pressed)] {
                    #expect(near(look.left, look.top) && near(look.right, look.top),
                            "\(name) dark=\(dark) @\(Int(scale))x: \(look.left) \(look.right) vs \(look.top)")
                }
                #expect(!near(hover.left, rest.left) && !near(pressed.left, rest.left) && !near(pressed.left, hover.left),
                        "dark=\(dark) @\(Int(scale))x: the states differ at the new edge")
            }
        }
    }

    /// S7 (law b): while the save button is busy no sequence of 1–4 values changes its frame, title, tooltip or label,
    /// from either start; the first update after busy shows the last value as a fresh strip does.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleFrozenWhileBusy() {
        var sequences: [[Bool]] = [[]]
        var all: [[Bool]] = []
        for _ in 1...4 {
            sequences = sequences.flatMap { [$0 + [false], $0 + [true]] }
            all += sequences
        }
        #expect(all.count == 30)
        for start in [false, true] {
            for sequence in all {
                let host = TitleHost(state(start))
                defer { host.close() }
                host.strip.update(state(start, busy: .save))
                let frozen = host.look
                for value in sequence {
                    host.strip.update(state(value, busy: .save))
                    #expect(host.look == frozen, "start \(start) \(sequence) at \(value)")
                }
                host.strip.update(state(sequence.last!))
                let fresh = TitleHost(state(sequence.last!))
                defer { fresh.close() }
                #expect(host.look == fresh.look, "start \(start) \(sequence): after busy")
            }
        }
    }

    /// S8 (L14): after busy the accessible name is the new title, not the one from before; both directions.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleLabelAfterBusyIsCurrent() {
        for (from, to) in [(false, true), (true, false)] {
            let host = TitleHost(state(from))
            defer { host.close() }
            host.strip.update(state(from, busy: .save))
            host.strip.update(state(to, busy: .save))
            host.strip.update(state(to))
            let name = to ? "Save…" : "Save"
            #expect(host.save.accessibilityLabel() == name, "\(from) → \(to)")
            #expect(host.save.title == name && host.save.toolTip == "\(name) ⌘S", "\(from) → \(to)")
            #expect(host.save.spinner == nil)
        }
    }

    /// S9 (law a): updating twice equals updating once, and 存储 → 存储… → 存储 restores everything; 12 base states,
    /// light and dark.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleRoundTripAndIdempotent() {
        for dark in [false, true] {
            let host = TitleHost(dark: dark)
            defer { host.close() }
            for base in baseStates {
                host.strip.update(base)
                let a = host.look
                host.strip.update(base)
                #expect(host.look == a, "idempotent at rest: \(base)")
                host.strip.update(with(base, opensPanel: true))
                let c = host.look
                host.strip.update(with(base, opensPanel: true))
                #expect(host.look == c, "idempotent for the panel: \(base)")
                #expect(c != a)
                host.strip.update(base)
                #expect(host.look == a, "round trip: \(base)")
            }
        }
    }

    /// S10 (L12): the focus configuration and the window's first responder are unchanged by the title change.
    @Test(.timeLimit(.minutes(2))) func annotateSavePanelTitleFocusConfigurationUnchanged() {
        let host = TitleHost()
        defer { host.close() }
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 100, height: 22))
        host.container.addSubview(field)
        #expect(host.window.makeFirstResponder(field))
        let responder = host.window.firstResponder
        let before = (host.save.refusesFirstResponder, host.save.focusRingType, host.save.isEnabled, host.save.keyEquivalent)
        let identity = ObjectIdentifier(host.save)
        host.strip.update(state(true))
        let after = (host.save.refusesFirstResponder, host.save.focusRingType, host.save.isEnabled, host.save.keyEquivalent)
        #expect(before == after)
        #expect(ObjectIdentifier(host.strip.button(.save)) == identity, "the same button")
        #expect(host.window.firstResponder === responder)
    }
}
