import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #1220 (P7-11, EDIT-07): page 39 (annotate.html, sha256 9b2c8e84…) button states on every strip button, light and dark.
// Oracle: annotate.html:123-139 (#1219 button states) and states/README.md:68-70 (按下填充例外); never DesignColor, so the
// render checks do not compare the code with itself. Matrix: .claude/tdd-guardian/tests-20261225-i1220.md (cases 1.x–3.x).

// MARK: - Host

/// An opaque `--color-bg` backdrop, so every strip pixel is opaque.
@MainActor private final class StateContainer: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            DesignColor.canvasBackground.nsColor.setFill()
            bounds.fill()
        }
    }
}

/// The pointer the buttons see, in window coordinates; nil = outside the window.
@MainActor private final class Pointer { var location: NSPoint? }

private let defaultState = AnnotateStripState(tool: .rectangle, canUndo: true, canRedo: true, canSave: true, canCopy: true)
private let toolItems: [AnnotateStripItem] = [.select, .arrow, .rectangle, .text, .highlighter, .pen, .redact, .crop, .step,
                                              .undo, .redo]
private let textItems: [AnnotateStripItem] = [.copy, .save, .done]
/// issue690StripItemGeometry's table (document top-left points).
private let geometry: [AnnotateStripItem: CGRect] = {
    var table: [AnnotateStripItem: CGRect] = [:]
    for (item, top) in zip(toolItems, [CGFloat(4), 49, 83, 117, 151, 185, 219, 253, 287, 332, 366]) {
        table[item] = CGRect(x: 8, y: top, width: 32, height: 32)
    }
    for (item, top) in zip(textItems, [CGFloat(411), 439, 478]) { table[item] = CGRect(x: 4, y: top, width: 40, height: 26) }
    return table
}()

@MainActor private final class Host {
    let strip = AnnotateStripView(frame: .zero)
    let container: StateContainer
    let window: NSWindow
    let pointer = Pointer()
    var log: [AnnotateStripAction] = []
    /// Whether the strip buttons run their own press loop (checked on the first press).
    var trackingObservable: Bool?
    private var timestamp = ProcessInfo.processInfo.systemUptime

    init(_ size: CGSize = CGSize(width: 1280, height: 800), dark: Bool = false, state: AnnotateStripState = defaultState,
         inject: Bool = true) {
        _ = NSApplication.shared
        container = StateContainer(frame: NSRect(origin: .zero, size: size))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        container.addSubview(strip)
        strip.update(state)
        strip.onAction = { [unowned self] in self.log.append($0) }
        if inject {
            for item in AnnotateStripItem.allCases {
                button(item).pointerLocation = { [pointer] in pointer.location }
                button(item).windowNumberAtPoint = { [unowned window] _ in window.windowNumber }
            }
        }
        container.layoutSubtreeIfNeeded()
    }

    func close() { window.close() }
    func setDark(_ dark: Bool) { container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
    func button(_ item: AnnotateStripItem) -> AnnotateButton { strip.button(item) as! AnnotateButton }
    static func filled(_ item: AnnotateStripItem, _ state: AnnotateStripState) -> Bool {
        let selected: [AnnotateTool: AnnotateStripItem] = [.select: .select, .arrow: .arrow, .rectangle: .rectangle,
            .text: .text, .highlighter: .highlighter, .pen: .pen, .redact: .redact, .crop: .crop, .step: .step]
        return item == .save || state.tool.flatMap { selected[$0] } == item
    }

    /// A glyph-free point inside the radius-6 shape, in the button's own coordinates.
    func samplePoint(_ item: AnnotateStripItem) -> CGPoint {
        let b = button(item).bounds
        return CGPoint(x: b.minX + (textItems.contains(item) ? 2 : 3), y: b.midY)
    }
    func centreInWindow(_ item: AnnotateStripItem) -> NSPoint {
        let b = button(item).bounds
        return button(item).convert(NSPoint(x: b.midX, y: b.midY), to: nil)
    }
    func windowPoint(_ item: AnnotateStripItem, dx: CGFloat) -> NSPoint {
        let b = button(item).bounds
        return button(item).convert(NSPoint(x: b.minX + dx, y: b.midY), to: nil)
    }

    // Rendering
    func render(_ view: NSView? = nil) throws -> NSBitmapImageRep {
        let view = view ?? container
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        rep.setProperty(.colorSyncProfileData, withValue: try #require(NSColorSpace.sRGB.iccProfileData))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
    /// sRGB 0…255 (+ alpha 0…1) at `point` given in `source`'s coordinates, read from a render of `target`.
    func pixel(_ rep: NSBitmapImageRep, _ target: NSView, _ point: CGPoint, from source: NSView) -> [Double] {
        var p = source.convert(point, to: target)
        if !target.isFlipped { p.y = target.bounds.height - p.y }
        let scale = CGFloat(rep.pixelsWide) / target.bounds.width
        return srgbPixel(rep, Int(p.x * scale), Int(p.y * scale))
    }
    func sample(_ rep: NSBitmapImageRep, _ item: AnnotateStripItem, in target: NSView? = nil) -> [Double] {
        pixel(rep, target ?? container, samplePoint(item), from: button(item))
    }
    /// The button's pixels in a container render, as bytes.
    func region(_ rep: NSBitmapImageRep, _ item: AnnotateStripItem) -> [Int] {
        let frame = button(item).convert(button(item).bounds, to: container)
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        var out: [Int] = []
        var p = [Int](repeating: 0, count: 4)
        for y in Int(frame.minY * scale)..<Int(frame.maxY * scale) {
            for x in Int(frame.minX * scale)..<Int(frame.maxX * scale) {
                rep.getPixel(&p, atX: x, y: y)
                out.append(contentsOf: p)
            }
        }
        return out
    }
    /// The button's pixels in a container render, as sRGB triples.
    func regionPixels(_ rep: NSBitmapImageRep, _ item: AnnotateStripItem) -> [[Double]] {
        let frame = button(item).convert(button(item).bounds, to: container)
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        var out: [[Double]] = []
        for y in Int(frame.minY * scale)..<Int(frame.maxY * scale) {
            for x in Int(frame.minX * scale)..<Int(frame.maxX * scale) { out.append(Array(srgbPixel(rep, x, y).prefix(3))) }
        }
        return out
    }

    /// The button's pixels without the four 6 pt corner squares, where the radius-6 fill leaves the panel showing
    /// (counted as glyph against the pressed fill otherwise).
    func pixelsInsideCorners(_ rep: NSBitmapImageRep, _ item: AnnotateStripItem) -> [[Double]] {
        let frame = button(item).convert(button(item).bounds, to: container)
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        let corner = Int(6 * scale)
        let xs = Int(frame.minX * scale)..<Int(frame.maxX * scale), ys = Int(frame.minY * scale)..<Int(frame.maxY * scale)
        var out: [[Double]] = []
        for y in ys {
            for x in xs {
                let nearX = x < xs.lowerBound + corner || x >= xs.upperBound - corner
                let nearY = y < ys.lowerBound + corner || y >= ys.upperBound - corner
                if nearX && nearY { continue }
                out.append(Array(srgbPixel(rep, x, y).prefix(3)))
            }
        }
        return out
    }

    // Hover drive: the pointer model plus the event AppKit would send.
    func enterExit(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
        NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
                               userData: nil)!
    }
    func hover(_ item: AnnotateStripItem) {
        pointer.location = centreInWindow(item)
        button(item).mouseEntered(with: enterExit(.mouseEntered, pointer.location!))
    }
    func unhover(_ item: AnnotateStripItem) {
        let last = pointer.location ?? .zero
        pointer.location = nil
        button(item).mouseExited(with: enterExit(.mouseExited, last))
    }

    // Press drive. Nothing is posted to the app's queue: in this test process a posted event stops the main run
    // loop on its next turn, which ends the run after the current test. The strip's own loop is fed scripted events
    // through `nextTrackingEvent` instead (its default reads the window's queue; the device smoke covers that).
    func mouse(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
        timestamp += 0.01
        return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: timestamp,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                  pressure: type == .leftMouseUp ? 0 : 1)!
    }
    /// Presses `item` at its centre, drags through `path` and releases at `release` (window points). Returns
    /// `isHighlighted` as each event is pulled (the value the previous event left).
    @discardableResult
    func press(_ item: AnnotateStripItem, path: [NSPoint], release: NSPoint,
               onEvent: ((NSEvent) -> Void)? = nil) -> [Bool] {
        let b = button(item)
        // AppKit's own NSButtonCell loop reads the real queue (it neither takes a script nor reports what it pulls),
        // so a press is only driven through the strip's own loop.
        if trackingObservable == nil {
            let sel = #selector(NSResponder.mouseDown(with:))
            trackingObservable = class_getMethodImplementation(AnnotateButton.self, sel)
                != class_getMethodImplementation(NSButton.self, sel)
        }
        guard trackingObservable == true else {
            Issue.record("\(item): the strip buttons have no press loop of their own; case not driven")
            return []
        }
        var seen: [Bool] = []
        var script = path.map { mouse(.leftMouseDragged, $0) } + [mouse(.leftMouseUp, release)]
        b.nextTrackingEvent = { _ in script.isEmpty ? nil : script.removeFirst() }
        b.trackingObserver = { event in
            seen.append(b.isHighlighted)
            onEvent?(event)
        }
        defer {
            b.trackingObserver = nil
            b.nextTrackingEvent = { _ in nil }
        }
        b.mouseDown(with: mouse(.leftMouseDown, centreInWindow(item)))
        if b.isEnabled && !script.isEmpty { Issue.record("\(item): the press loop stopped before the release") }
        return seen
    }
}

// MARK: - Oracle

private typealias CSSColor = PinnedDesign.Color

private struct Oracle {
    let hover: CSSColor, accentHover: CSSColor, accentFill: CSSColor, text: CSSColor
    var pressedPlain: CSSColor { CSSColor(red: text.red, green: text.green, blue: text.blue, alpha: 0.16) }
    let pressedFilled: CSSColor
    init(dark: Bool) throws {
        let page = try PinnedDesign.page("annotate", appearance: dark ? "dark" : "light")
        func token(_ name: String) throws -> CSSColor { try page.color(":root", name, viewport: 1280) }
        hover = try token("--color-hover")
        accentHover = try token("--color-accent-fill-hover")
        accentFill = try token("--color-accent-fill")
        text = try token("--color-text")
        // annotate.html:134 (light: 76% fill + 24% text) and :138 (dark: 76% fill + 24% #000).
        let partner = dark ? CSSColor(red: 0, green: 0, blue: 0, alpha: 1) : text
        pressedFilled = CSSColor(red: accentFill.red * 0.76 + partner.red * 0.24,
                                 green: accentFill.green * 0.76 + partner.green * 0.24,
                                 blue: accentFill.blue * 0.76 + partner.blue * 0.24, alpha: 1)
    }
}

/// Porter–Duff source-over in sRGB 0…255 with the rest pixel's own alpha.
private func over(_ fill: CSSColor, _ rest: [Double]) -> [Double] {
    let fa: Double = fill.alpha
    let ra: Double = rest.count > 3 ? rest[3] : 1
    let restWeight: Double = ra * (1 - fa)
    let outA: Double = fa + restWeight
    let f: [Double] = [fill.red * 255, fill.green * 255, fill.blue * 255]
    var out: [Double] = []
    for i in 0..<3 { out.append((f[i] * fa + rest[i] * restWeight) / outA) }
    return out + [outA]
}

private func near(_ a: [Double], _ b: [Double], _ tolerance: Double = 2) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance }
}
private func rgb(_ c: CSSColor) -> [Double] { [c.red * 255, c.green * 255, c.blue * 255, 1] }

/// The sRGB components of a (dynamic) colour under an appearance.
@MainActor private func resolved(_ color: NSColor, dark: Bool) -> [Double] {
    var out: [Double] = []
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        let c = color.usingColorSpace(.sRGB)!
        out = [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255, c.alphaComponent]
    }
    return out
}

private let plainSamples: [AnnotateStripItem] = [.arrow, .undo, .copy, .done]
private let filledSamples: [AnnotateStripItem] = [.rectangle, .save]
private let pressSamples: [AnnotateStripItem] = [.arrow, .rectangle, .copy, .save]

/// Serialized: the press cases swap each button's event source and observer, and the hover cases share one pointer
/// model per host; one at a time keeps every case's events its own.
@Suite(.serialized) @MainActor struct Issue1220StripStateTests {

// MARK: - 1.x design oracle

@Test(.timeLimit(.minutes(2))) @MainActor func issue1220DesignOracleMatchesPinnedCSS() throws {
    for dark in [false, true] {
        let oracle = try Oracle(dark: dark)
        let plain = resolved(AnnotatePaint.stripPressedPlain, dark: dark)
        let filled = resolved(AnnotatePaint.stripPressedFilled, dark: dark)
        #expect(near(plain, rgb(oracle.text), 1) && abs(plain[3] - 0.16) <= 1.0 / 255, "pressed plain dark=\(dark): \(plain)")
        #expect(near(filled, rgb(oracle.pressedFilled), 1) && filled[3] == 1, "pressed filled dark=\(dark): \(filled)")
        #expect(near(filled, dark ? [22, 59, 164] : [34, 81, 185], 1), "README 按下填充例外 dark=\(dark): \(filled)")
        // The hover fills reuse the registry tokens, which must equal the page's tokens.
        #expect(near(DesignColor.hoverBackground.components(dark ? .dark : .light).map { $0 * 255 }, rgb(oracle.hover), 1))
        #expect(abs(DesignColor.hoverBackground.components(dark ? .dark : .light)[3] - oracle.hover.alpha) <= 1.0 / 255)
        #expect(near(DesignColor.primaryFillHover.components(dark ? .dark : .light).map { $0 * 255 }, rgb(oracle.accentHover), 1))
    }
    #expect(resolved(AnnotatePaint.stripPressedFilled, dark: false) != resolved(AnnotatePaint.stripPressedFilled, dark: true))
    // The rules themselves (annotate.html:128, :130, :132, :134, :138); a design change fails here instead of drifting.
    let page = try PinnedDesign.page("annotate")
    #expect(try page.exactDeclaration(".text-button.is-hover:not(:disabled):not(.primary)", "background") == "var(--color-hover)")
    #expect(try page.exactDeclaration(".text-button.primary.is-hover:not(:disabled)", "background")
            == "var(--color-accent-fill-hover)")
    #expect(try page.exactDeclaration(".text-button.is-pressed:not(:disabled):not(.primary)", "background")
            == "color-mix(in srgb, var(--color-text) 16%, transparent)")
    #expect(try page.exactDeclaration(".text-button.primary.is-pressed:not(:disabled)", "background")
            == "color-mix(in srgb, var(--color-accent-fill) 76%, var(--color-text))")
    #expect(try page.exactDeclaration(".theme-dark .text-button.primary.is-pressed:not(:disabled)", "background")
            == "color-mix(in srgb, var(--color-accent-fill) 76%, #000)")
    #expect(try page.exactDeclaration(".tool[aria-pressed=\"true\"].is-pressed:not(:disabled)", "background")
            == "color-mix(in srgb, var(--color-accent-fill) 76%, var(--color-text))")
}

// MARK: - 2.x painted look

/// 2.1, 2.2, 2.6, 2.12 (hover half).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220HoverFillsRendered() throws {
    for dark in [false, true] {
        let oracle = try Oracle(dark: dark)
        let host = Host(dark: dark)
        defer { host.close() }
        let rest = try host.render()
        for item in plainSamples + filledSamples {
            host.hover(item)
            let rep = try host.render()
            let expected = over(filledSamples.contains(item) ? oracle.accentHover : oracle.hover, host.sample(rest, item))
            #expect(near(host.sample(rep, item), expected), "\(item) dark=\(dark): \(host.sample(rep, item)) vs \(expected)")
            if filledSamples.contains(item) {
                #expect(!near(host.sample(rep, item), host.sample(rest, item)), "\(item) dark=\(dark): hover differs from rest")
            }
            for other in AnnotateStripItem.allCases where other != item {
                #expect(near(host.sample(rep, other), host.sample(rest, other)), "only \(item) hovers, not \(other)")
            }
            // Radius 6: the corner stays the rest pixel.
            let corner = CGPoint(x: 0.5, y: 0.5)
            #expect(near(host.pixel(rep, host.container, corner, from: host.button(item)),
                         host.pixel(rest, host.container, corner, from: host.button(item))), "\(item) corner dark=\(dark)")
            host.unhover(item)
        }
        #expect(host.region(try host.render(), .copy) == host.region(rest, .copy), "unhovered = rest")
    }
    // 2.12: a live appearance switch repaints the held hover in the new appearance.
    let darkOracle = try Oracle(dark: true), lightOracle = try Oracle(dark: false)
    let darkRestHost = Host(dark: true)
    let darkRest = try darkRestHost.render()
    defer { darkRestHost.close() }
    for item: AnnotateStripItem in [.copy, .save] {
        let host = Host()
        defer { host.close() }
        let lightRest = try host.render()
        host.hover(item)
        _ = try host.render()
        host.setDark(true)
        let rep = try host.render()
        let fill = item == .save ? darkOracle.accentHover : darkOracle.hover
        let expected = over(fill, darkRestHost.sample(darkRest, item))
        #expect(near(host.sample(rep, item), expected), "\(item) after the switch: \(host.sample(rep, item)) vs \(expected)")
        let light = over(item == .save ? lightOracle.accentHover : lightOracle.hover, host.sample(lightRest, item))
        #expect(!near(host.sample(rep, item), light), "\(item) is not the light value")
    }
}

/// 2.3, 2.4, 2.5, 2.6, 2.12 (pressed half).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressedFillsRendered() throws {
    for dark in [false, true] {
        let oracle = try Oracle(dark: dark)
        let host = Host(dark: dark)
        defer { host.close() }
        let rest = try host.render()
        for item in plainSamples + filledSamples {
            let filled = filledSamples.contains(item)
            host.button(item).isHighlighted = true
            let rep = try host.render()
            let expected = filled ? rgb(oracle.pressedFilled) : over(oracle.pressedPlain, host.sample(rest, item))
            #expect(near(host.sample(rep, item), expected), "\(item) dark=\(dark): \(host.sample(rep, item)) vs \(expected)")
            let corner = CGPoint(x: 0.5, y: 0.5)
            #expect(near(host.pixel(rep, host.container, corner, from: host.button(item)),
                         host.pixel(rest, host.container, corner, from: host.button(item))), "\(item) corner dark=\(dark)")
            // 2.5: pressed wins over hover.
            host.hover(item)
            let both = try host.render()
            #expect(near(host.sample(both, item), expected), "\(item) dark=\(dark): pressed wins over hover")
            if filled {
                let hoverValue = over(oracle.accentHover, host.sample(rest, item))
                #expect(!near(host.sample(both, item), hoverValue), "\(item): pressed is not hover")
            }
            host.unhover(item)
            host.button(item).isHighlighted = false
            #expect(host.region(try host.render(), item) == host.region(rest, item), "\(item) dark=\(dark): back to rest")
        }
    }
    // 2.12: the held press follows a live appearance switch.
    let darkOracle = try Oracle(dark: true)
    for item: AnnotateStripItem in [.rectangle, .save] {
        let host = Host()
        defer { host.close() }
        host.button(item).isHighlighted = true
        _ = try host.render()
        host.setDark(true)
        let rep = try host.render()
        #expect(near(host.sample(rep, item), rgb(darkOracle.pressedFilled)), "\(item) after the switch: \(host.sample(rep, item))")
        #expect(!near(host.sample(rep, item), [34, 81, 185]))
    }
}

/// 2.7: the glyph survives the press in its own colour (native highlight painting is off).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220GlyphSurvivesPress() throws {
    func glyph(_ pixels: [[Double]], flat: [Double]) -> [[Double]] {
        pixels.filter { p in zip(p, flat).contains { abs($0 - $1) > 24 } }
    }
    func luminance(_ p: [Double]) -> Double { 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2] }
    for dark in [false, true] {
        let host = Host(dark: dark)
        defer { host.close() }
        for item: AnnotateStripItem in [.arrow, .copy, .save] {
            let restRep = try host.render()
            let restFlat = Array(host.sample(restRep, item).prefix(3))
            let restGlyph = glyph(host.pixelsInsideCorners(restRep, item), flat: restFlat)
            host.button(item).isHighlighted = true
            let pressedRep = try host.render()
            host.button(item).isHighlighted = false
            let pressedFlat = Array(host.sample(pressedRep, item).prefix(3))
            let pressedGlyph = glyph(host.pixelsInsideCorners(pressedRep, item), flat: pressedFlat)
            #expect(restGlyph.count > 20 && pressedGlyph.count > 20, "\(item) dark=\(dark): \(restGlyph.count), \(pressedGlyph.count)")
            #expect(Double(pressedGlyph.count) >= Double(restGlyph.count) * 0.75
                    && Double(pressedGlyph.count) <= Double(restGlyph.count) * 1.25, "\(item) dark=\(dark)")
            // The most-covered glyph pixel keeps its colour: darkest on a light plain button, brightest otherwise.
            let brightest = item == .save || dark
            let pick: ([[Double]]) -> [Double]? = { set in
                brightest ? set.max { luminance($0) < luminance($1) } : set.min { luminance($0) < luminance($1) }
            }
            if let r = pick(restGlyph), let p = pick(pressedGlyph) {
                #expect(near(r, p, 8), "\(item) dark=\(dark): glyph \(r) vs pressed \(p)")
                if item == .save { #expect(near(p, [255, 255, 255], 8), "存储's title stays white: \(p)") }
            }
        }
    }
}

/// 2.8 (law a) and 2.9.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220DisabledShowsNoStateFillProperty() throws {
    let disabled = AnnotateStripState(tool: .rectangle, canUndo: false, canRedo: false, canSave: false, canCopy: false)
    for dark in [false, true] {
        let host = Host(dark: dark, state: disabled)
        defer { host.close() }
        let baseline = try host.render()
        for item: AnnotateStripItem in [.undo, .redo, .copy, .save] {
            for hovered in [false, true] {
                for pressed in [false, true] {
                    if hovered { host.hover(item) }
                    host.button(item).isHighlighted = pressed
                    let rep = try host.render()
                    #expect(host.region(rep, item) == host.region(baseline, item), "\(item) dark=\(dark) h=\(hovered) p=\(pressed)")
                    host.button(item).isHighlighted = false
                    if hovered { host.unhover(item) }
                }
            }
        }
        // 2.9: disabled is .35, not "no drawing".
        let oracle = try Oracle(dark: dark)
        let enabled = Host(dark: dark)
        defer { enabled.close() }
        let enabledRep = try enabled.render()
        let panel = host.sample(baseline, .copy)
        let dimmed = over(CSSColor(red: oracle.accentFill.red, green: oracle.accentFill.green, blue: oracle.accentFill.blue,
                                   alpha: 0.35), panel)
        #expect(near(host.sample(baseline, .save), dimmed), "disabled 存储 dark=\(dark): \(host.sample(baseline, .save))")
        #expect(host.region(baseline, .undo) != enabled.region(enabledRep, .undo), "disabled undo is dimmed")
    }
}

/// 2.10 (#502).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220FocusConfigurationUnchanged() {
    let host = Host()
    defer { host.close() }
    // Only the configuration: the strip buttons refused first responder before #1220 too, so no ring is drawn and
    // the rendered ring is NOT VERIFIED.
    for item in AnnotateStripItem.allCases {
        #expect(host.strip.button(item).focusRingType == .default, "\(item)")
        #expect(host.strip.button(item).refusesFirstResponder, "\(item)")
    }
}

/// 2.11 (law c): no state or title change moves a frame, English and zh-Hans.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220FramesUnchangedEnglishAndChinese() {
    let host = Host()
    defer { host.close() }
    func check(_ label: String) {
        host.strip.layoutSubtreeIfNeeded()
        for item in AnnotateStripItem.allCases { #expect(host.button(item).frame == geometry[item], "\(item) \(label)") }
    }
    for titles in [["Copy", "Save", "Done"], ["拷贝", "存储", "完成"]] {
        for (item, title) in zip(textItems, titles) { host.button(item).title = title }
        for enabled in [false, true] {
            for tool: AnnotateTool? in [nil, .rectangle, .crop] {
                host.strip.update(AnnotateStripState(tool: tool, canUndo: enabled, canRedo: enabled, canSave: enabled,
                                                     canCopy: enabled))
                check("\(titles[0]) enabled=\(enabled) tool=\(String(describing: tool))")
                for item in AnnotateStripItem.allCases {
                    host.hover(item)
                    check("\(item) hovered")
                    host.unhover(item)
                    host.button(item).isHighlighted = true
                    check("\(item) pressed")
                    host.button(item).isHighlighted = false
                }
            }
        }
    }
}

// MARK: - 3.x lifecycle


/// 3.1 probe: the press drive works.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressInsideReleaseOneAction() {
    let host = Host()
    defer { host.close() }
    let seen = host.press(.copy, path: [], release: host.centreInWindow(.copy))
    #expect(host.log == [.copy])
    #expect(!host.button(.copy).isHighlighted)
    #expect(seen == [true], "\(seen)")
}

/// 3.2: press, drag out, release outside: no action, rest look.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressDragOutReleaseNoAction() throws {
    let host = Host()
    defer { host.close() }
    for item in pressSamples {
        let before = try host.render()
        let out1 = host.windowPoint(item, dx: -20), out2 = host.windowPoint(item, dx: -30)
        let seen = host.press(item, path: [out1, out2], release: out2)
        #expect(host.log.isEmpty, "\(item): \(host.log)")
        #expect(seen == [true, false, false], "\(item): \(seen)")
        #expect(!host.button(item).isHighlighted)
        #expect(host.region(try host.render(), item) == host.region(before, item), "\(item) back to rest")
    }
}

/// 3.3: press, drag out and back, release inside: the pressed look returns, one action.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressDragOutAndBackReleaseOneAction() throws {
    let host = Host()
    defer { host.close() }
    let oracle = try Oracle(dark: false)
    let rest = try host.render()
    for item in pressSamples {
        host.log = []
        var atRelease: [Double]?
        let seen = host.press(item, path: [host.windowPoint(item, dx: -20), host.centreInWindow(item)],
                              release: host.centreInWindow(item)) { event in
            if event.type == .leftMouseUp, let rep = try? host.render() { atRelease = host.sample(rep, item) }
        }
        #expect(seen == [true, false, true], "\(item): \(seen)")
        let expected = filledSamples.contains(item) ? rgb(oracle.pressedFilled) : over(oracle.pressedPlain, host.sample(rest, item))
        #expect(atRelease.map { near($0, expected) } == true, "\(item) at release: \(String(describing: atRelease))")
        #expect(host.log.count == 1, "\(item): \(host.log)")
        #expect(!host.button(item).isHighlighted)
    }
}

/// 3.4: a tracked press on a disabled button does nothing.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressOnDisabledDoesNothing() throws {
    let host = Host(state: AnnotateStripState(tool: .rectangle, canUndo: false, canRedo: false, canSave: false, canCopy: false))
    defer { host.close() }
    for item: AnnotateStripItem in [.undo, .save] {
        let before = try host.render()
        let seen = host.press(item, path: [], release: host.centreInWindow(item))
        #expect(host.log.isEmpty && !seen.contains(true), "\(item): \(seen)")
        #expect(host.region(try host.render(), item) == host.region(before, item))
    }
}

/// 3.5 (law b): actions == releases inside.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressTrackingActionCountProperty() {
    let host = Host()
    defer { host.close() }
    var expectedTotal = 0
    for seed in UInt64(1)...40 {
        var random = StateRandom(seed: seed)
        let item = AnnotateStripItem.allCases.randomElement(using: &random)!
        let inside = host.centreInWindow(item), outside = host.windowPoint(item, dx: -20)
        let path = (0..<Int.random(in: 1...5, using: &random)).map { _ in Bool.random(using: &random) ? inside : outside }
        let releaseInside = Bool.random(using: &random)
        let before = host.log.count
        host.press(item, path: path, release: releaseInside ? inside : outside)
        let expected = releaseInside ? 1 : 0
        expectedTotal += expected
        #expect(host.log.count - before == expected, "seed \(seed) \(item)")
        #expect(!host.button(item).isHighlighted, "seed \(seed)")
    }
    #expect(host.log.count == expectedTotal)
}

/// 3.6: no stuck hover after a disable; re-enabled under the pointer it hovers again.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220NoStuckHoverAfterDisable() throws {
    let oracle = try Oracle(dark: false)
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    let disabledState = AnnotateStripState(tool: .rectangle, canUndo: false, canRedo: true, canSave: true, canCopy: true)
    host.strip.update(disabledState)
    let disabledRest = try host.render()
    host.strip.update(defaultState)
    host.hover(.undo)
    host.clearDirty()
    host.strip.update(disabledState)
    #expect(host.button(.undo).needsDisplay, "disabling under the pointer repaints")
    #expect(host.region(try host.render(), .undo) == host.region(disabledRest, .undo), "disabled: no hover")
    host.clearDirty()
    host.strip.update(defaultState)
    #expect(host.button(.undo).needsDisplay)
    #expect(near(host.sample(try host.render(), .undo), over(oracle.hover, host.sample(rest, .undo))), "re-enabled under the pointer")
    host.pointer.location = nil
    host.strip.update(disabledState)
    host.strip.update(defaultState)
    #expect(host.region(try host.render(), .undo) == host.region(rest, .undo), "re-enabled with the pointer gone")
}

/// 3.7 (OQ-1): no stuck hover after a scroll; the button now under the pointer hovers.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220NoStuckHoverAfterScroll() throws {
    let oracle = try Oracle(dark: false)
    let host = Host(CGSize(width: 1280, height: 480))
    defer { host.close() }
    let rest = try host.render()
    let restArrow = host.sample(rest, .arrow)
    host.hover(.arrow)
    host.clearDirty()
    let clip = host.strip.scrollView.contentView
    clip.scroll(to: NSPoint(x: 0, y: 34))
    host.strip.scrollView.reflectScrolledClipView(clip)
    #expect(host.button(.arrow).needsDisplay && host.button(.rectangle).needsDisplay, "both repaint")
    let rep = try host.render()
    #expect(near(host.sample(rep, .arrow), restArrow), "the old button is rest: \(host.sample(rep, .arrow))")
    #expect(near(host.sample(rep, .rectangle), rgb(oracle.accentHover)), "the selected tool now under the pointer hovers")
    // The pointer on the 2 pt gap between 箭头 (49…81) and 矩形 (83…115) in the document: no button hovers.
    host.clearDirty()
    let pointerTop = host.container.bounds.height - host.pointer.location!.y // window points are bottom-left
    let pointerInStrip = pointerTop - host.strip.frame.minY
    clip.scroll(to: NSPoint(x: 0, y: 82 - pointerInStrip))
    host.strip.scrollView.reflectScrolledClipView(clip)
    #expect(host.button(.rectangle).needsDisplay)
    let gap = try host.render()
    #expect(near(host.sample(gap, .arrow), restArrow), "no hover on the gap")
    #expect(near(host.sample(gap, .rectangle), rgb(oracle.accentFill)), "no hover on the gap")
}

/// 3.8: no stuck hover after hide/unhide.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220NoStuckHoverAfterHide() throws {
    let oracle = try Oracle(dark: false)
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    host.hover(.copy)
    host.strip.isHidden = true
    host.pointer.location = nil
    host.clearDirty()
    host.strip.isHidden = false
    #expect(host.region(try host.render(), .copy) == host.region(rest, .copy), "the pointer left while hidden")
    host.hover(.copy)
    host.strip.isHidden = true
    host.strip.isHidden = false
    #expect(host.button(.copy).needsDisplay)
    #expect(near(host.sample(try host.render(), .copy), over(oracle.hover, host.sample(rest, .copy))), "still under the pointer")
}

/// 3.9: no stuck hover after leaving the window, both ways.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220NoStuckHoverAfterLeavingWindow() throws {
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    host.hover(.done)
    host.unhover(.done)
    #expect(host.region(try host.render(), .done) == host.region(rest, .done), "the pointer left the window")
    host.hover(.done)
    host.strip.removeFromSuperview()
    let other = Host()
    defer { other.close() }
    other.strip.removeFromSuperview()
    host.pointer.location = nil
    other.container.addSubview(host.strip)
    other.container.layoutSubtreeIfNeeded()
    let rep = try other.render()
    #expect(near(host.pixel(rep, other.container, host.samplePoint(.done), from: host.button(.done)),
                 host.sample(rest, .done)), "re-added elsewhere with the pointer gone: rest")
}

/// 3.10 + 3.14 (law a): hover follows the pointer across random lifecycles, and every change repaints.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220HoverMatchesPointerInvariantProperty() throws {
    let oracle = try Oracle(dark: false)
    let host = Host(CGSize(width: 1280, height: 480))
    defer { host.close() }
    var state = defaultState
    var attached = true
    var random = StateRandom(seed: 1220)
    let stripRest = try host.render(host.strip)
    let panel = host.sample(stripRest, .arrow, in: host.strip)
    let restAccent = host.sample(stripRest, .save, in: host.strip)

    func enabled(_ item: AnnotateStripItem) -> Bool {
        switch item {
        case .undo: state.canUndo
        case .redo: state.canRedo
        case .copy: state.canCopy
        case .save: state.canSave
        default: true
        }
    }
    func under(_ item: AnnotateStripItem) -> Bool {
        guard attached, !host.strip.isHidden, let p = host.pointer.location else { return false }
        let b = host.button(item)
        // The button's own visible part (visibleRect is not clipped to bounds from macOS 14).
        let visible = b.convert(b.visibleRect.intersection(b.bounds), to: nil)
        return !visible.isEmpty && visible.contains(p)
    }
    func model() -> [AnnotateStripItem: Bool] {
        Dictionary(uniqueKeysWithValues: AnnotateStripItem.allCases.map { ($0, under($0) && enabled($0)) })
    }
    /// Moves the pointer and sends the exit/enter AppKit would send for the buttons it leaves and reaches.
    func move(to point: NSPoint?) {
        let before = Dictionary(uniqueKeysWithValues: AnnotateStripItem.allCases.map { ($0, under($0)) })
        let last = host.pointer.location ?? .zero
        host.pointer.location = point
        for item in AnnotateStripItem.allCases where attached && !host.strip.isHidden {
            if before[item] == true, !under(item) { host.button(item).mouseExited(with: host.enterExit(.mouseExited, last)) }
            if before[item] == false, under(item) {
                host.button(item).mouseEntered(with: host.enterExit(.mouseEntered, point!))
            }
        }
    }

    for step in 0..<200 {
        let before = model()
        host.clearDirty()
        let op = Int.random(in: 0..<10, using: &random)
        switch op {
        case 0...3:
            if Bool.random(using: &random) {
                let item = AnnotateStripItem.allCases.randomElement(using: &random)!
                move(to: host.centreInWindow(item))
            } else {
                let x = CGFloat.random(in: 1180...1280, using: &random), y = CGFloat.random(in: 0...480, using: &random)
                move(to: NSPoint(x: x, y: y))
            }
        case 4, 5:
            state = AnnotateStripState(tool: [nil, .select, .rectangle, .crop, .pen].randomElement(using: &random)!,
                                       canUndo: .random(using: &random), canRedo: .random(using: &random),
                                       canSave: .random(using: &random), canCopy: .random(using: &random))
            host.strip.update(state)
        case 6:
            let clip = host.strip.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(Int.random(in: 0...52, using: &random))))
            host.strip.scrollView.reflectScrolledClipView(clip)
        case 7:
            host.strip.isHidden.toggle()
        case 8:
            if attached { host.strip.removeFromSuperview() } else {
                host.container.addSubview(host.strip)
                host.container.layoutSubtreeIfNeeded()
            }
            attached.toggle()
        default:
            move(to: nil)
        }
        let after = model()
        // (i) frames never move.
        for item in AnnotateStripItem.allCases { #expect(host.button(item).frame == geometry[item], "step \(step) \(item)") }
        // (iv) 3.14: every button whose hover changed is repainted by the change itself.
        for item in AnnotateStripItem.allCases where before[item] != after[item] && attached && !host.strip.isHidden {
            #expect(host.button(item).needsDisplay, "step \(step) op \(op) \(item): hover changed without a repaint")
        }
        guard attached, !host.strip.isHidden else { continue }
        // (ii, iii) the look of every button matches the model.
        let rep = try host.render(host.strip)
        // Sample only where the point shows: inside the button's visible part and clear of the strip's radius-10
        // top and bottom ends, which clip or round off a half-scrolled button.
        func sampled(_ item: AnnotateStripItem) -> Bool {
            let b = host.button(item), point = host.samplePoint(item)
            let inStrip = b.convert(point, to: host.strip)
            let flippedY = host.strip.isFlipped ? inStrip.y : host.strip.bounds.height - inStrip.y
            return b.visibleRect.intersection(b.bounds).contains(point)
                && flippedY >= 10 && flippedY <= host.strip.bounds.height - 10
        }
        for item in AnnotateStripItem.allCases where sampled(item) {
            let filled = Host.filled(item, state)
            let restValue: [Double] = filled ? (enabled(item) ? restAccent
                : over(CSSColor(red: oracle.accentFill.red, green: oracle.accentFill.green, blue: oracle.accentFill.blue,
                                alpha: 0.35), panel)) : panel
            let expected = after[item] == true ? over(filled ? oracle.accentHover : oracle.hover, restValue) : restValue
            let actual = host.sample(rep, item, in: host.strip)
            #expect(near(actual, expected), "step \(step) op \(op) \(item) hovered=\(after[item]!): \(actual) vs \(expected)")
        }
    }
}

/// 3.11 (law c): key and VoiceOver press run once and leave no residue.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220KeyAndVoiceOverPressLeaveNoResidue() throws {
    let host = Host()
    defer { host.close() }
    let action: [AnnotateStripItem: AnnotateStripAction] = [.select: .tool(.select), .rectangle: .tool(.rectangle),
        .undo: .undo, .copy: .copy, .save: .save, .done: .done]
    for item: AnnotateStripItem in [.select, .rectangle, .undo, .copy, .save, .done] {
        for viaAX in [false, true] {
            host.strip.update(defaultState)
            let before = try host.render()
            host.log = []
            if viaAX { _ = host.button(item).accessibilityPerformPress() } else { host.button(item).performClick(nil) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.strip.update(defaultState)
            #expect(host.log == [action[item]!], "\(item) ax=\(viaAX): \(host.log)")
            for other in AnnotateStripItem.allCases { #expect(!host.button(other).isHighlighted, "\(item) ax=\(viaAX) \(other)") }
            #expect(host.region(try host.render(), item) == host.region(before, item), "\(item) ax=\(viaAX): no residue")
        }
    }
}

/// 3.12: press from hover, drag out, release outside: rest look, no hover residue.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressFromHoverDragOutReleaseRest() throws {
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    for item in pressSamples {
        host.hover(item)
        let out1 = host.windowPoint(item, dx: -20), out2 = host.windowPoint(item, dx: -30)
        host.press(item, path: [out1, out2], release: out2) { event in host.pointer.location = event.locationInWindow }
        host.button(item).mouseExited(with: host.enterExit(.mouseExited, out2))
        #expect(host.log.isEmpty, "\(item)")
        #expect(!host.button(item).isHighlighted)
        #expect(host.region(try host.render(), item) == host.region(rest, item), "\(item): neither pressed nor hover left")
        host.pointer.location = nil
    }
}

/// 3.19: press from hover and drag out: while the pointer is outside, before the release, the rest look (no hover
/// fill: AppKit's exit stays queued behind the loop's drag filter).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressFromHoverRestWhileDraggedOut() throws {
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    for item in pressSamples {
        host.hover(item)
        let path = [host.windowPoint(item, dx: -20), host.windowPoint(item, dx: -30), host.windowPoint(item, dx: -40)]
        var outside: [Bool] = []
        var index = 0
        host.press(item, path: path, release: path[2]) { event in
            if index > 0 { outside.append((try? host.region(host.render(), item)) == host.region(rest, item)) }
            index += 1
            host.pointer.location = event.locationInWindow
        }
        #expect(outside == [true, true, true], "\(item): rest look while dragged out \(outside)")
        host.button(item).mouseExited(with: host.enterExit(.mouseExited, path[2]))
        host.pointer.location = nil
    }
}

/// 3.13: press from hover, out and back, release inside: the hover look after release.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220PressFromHoverReleaseInsideShowsHover() throws {
    let oracle = try Oracle(dark: false)
    let host = Host()
    defer { host.close() }
    let rest = try host.render()
    for item in pressSamples {
        host.strip.update(defaultState)
        host.log = []
        host.hover(item)
        host.press(item, path: [host.windowPoint(item, dx: -20), host.centreInWindow(item)],
                   release: host.centreInWindow(item)) { event in host.pointer.location = event.locationInWindow }
        host.strip.update(defaultState)
        #expect(host.log.count == 1, "\(item): \(host.log)")
        #expect(!host.button(item).isHighlighted)
        let fill = filledSamples.contains(item) ? oracle.accentHover : oracle.hover
        let expected = over(fill, host.sample(rest, item))
        let actual = host.sample(try host.render(), item)
        #expect(near(actual, expected), "\(item): \(actual) vs hover \(expected)")
        host.unhover(item)
    }
}

/// 3.15: an enter/exit tracking area covers every strip button, after a scroll and a re-add too, without leaking.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220TrackingAreasCoverEveryButton() {
    let host = Host(CGSize(width: 1280, height: 480))
    defer { host.close() }
    func areas(_ item: AnnotateStripItem) -> Int {
        let b = host.button(item)
        let own = b.trackingAreas.filter {
            $0.owner === b && $0.options.contains(.mouseEnteredAndExited)
                && ($0.options.contains(.inVisibleRect) || $0.rect == b.bounds)
        }
        let strips = host.strip.trackingAreas.filter {
            $0.owner === host.strip && $0.options.contains(.mouseEnteredAndExited)
                && $0.rect.contains(b.convert(b.bounds, to: host.strip))
        }
        return own.count + strips.count
    }
    let fresh = Dictionary(uniqueKeysWithValues: AnnotateStripItem.allCases.map { ($0, areas($0)) })
    for item in AnnotateStripItem.allCases { #expect(fresh[item]! >= 1, "\(item)") }
    let clip = host.strip.scrollView.contentView
    clip.scroll(to: NSPoint(x: 0, y: 40))
    host.strip.scrollView.reflectScrolledClipView(clip)
    host.strip.removeFromSuperview()
    host.container.addSubview(host.strip)
    host.container.layoutSubtreeIfNeeded()
    for item in AnnotateStripItem.allCases {
        #expect(areas(item) >= 1 && areas(item) <= fresh[item]!, "\(item) after scroll and re-add: \(areas(item))")
    }
}

/// 3.16: the default provider reads the real pointer, in window coordinates.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220DefaultPointerProviderReadsWindow() {
    let host = Host(inject: false)
    defer { host.close() }
    for item: AnnotateStripItem in [.arrow, .copy] {
        let before = host.window.mouseLocationOutsideOfEventStream
        let read = host.button(item).pointerLocation()
        let after = host.window.mouseLocationOutsideOfEventStream
        #expect(read != nil && (read == before || read == after), "\(item): \(String(describing: read)) vs \(before)")
    }
    host.strip.removeFromSuperview()
    for item: AnnotateStripItem in [.arrow, .copy] { #expect(host.button(item).pointerLocation() == nil, "\(item)") }
}

/// 3.17: with no script the loop reads the window's own queue. Nothing there: it ends with no action and no pressed
/// look left behind. A release waiting there: pulled, and the action runs once. Reading the real queue ends the swift
/// test process after the suite (later suites never run), so this runs in a child process. #1263: the child ends
/// through `endExitTestChild`, with one exit on the main thread, so its coverage profile is written whole.
@Test(.timeLimit(.minutes(2))) func issue1220DefaultEventSourceReadsTheWindowQueue() async {
    await #expect(processExitsWith: .success) {
        await endExitTestChild {
            let failure = { () -> String? in
                _ = NSApplication.shared
                let host = Host()
                defer { host.close() }
                // Ordered in (off-screen): a posted event's location is rebased against the frame the window server
                // knows, which a window never ordered in may not have yet (intermittently the release landed outside).
                host.window.orderBack(nil)
                guard let rest = try? host.render() else { return "no rest render" }
                for (item, sent) in [(AnnotateStripItem.arrow, AnnotateStripAction.tool(.arrow)), (.save, .save)] {
                    let b = host.button(item)
                    b.nextTrackingEvent = nil
                    b.trackingDeadline = .distantPast
                    var pulled = 0
                    b.trackingObserver = { _ in pulled += 1 }
                    b.mouseDown(with: host.mouse(.leftMouseDown, host.centreInWindow(item)))
                    guard pulled == 0, host.log.isEmpty else { return "\(item): pulled \(pulled), sent \(host.log)" }
                    guard !b.isHighlighted, (try? host.region(host.render(), item)) == host.region(rest, item) else {
                        return "\(item): a pressed look was left behind"
                    }
                    host.window.postEvent(host.mouse(.leftMouseUp, host.centreInWindow(item)), atStart: false)
                    b.trackingDeadline = Date(timeIntervalSinceNow: 5)
                    b.mouseDown(with: host.mouse(.leftMouseDown, host.centreInWindow(item)))
                    guard pulled == 1, host.log == [sent], !b.isHighlighted else {
                        return "\(item): queued release pulled \(pulled), sent \(host.log)"
                    }
                    host.log = []
                }
                return nil
            }()
            return failure.map { "issue1220 3.17: \($0)" }
        }
    }
}

/// 3.18: the confirmation's buttons share the press loop (a release inside runs the action once, a release outside
/// none) but take no strip hover: no tracking area, no state fill.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220ConfirmationButtonsPressWithoutStripStates() throws {
    let host = Host()
    defer { host.close() }
    let confirmation = AnnotateSaveConfirmationView(fileName: "a-annotated.png")
    host.container.addSubview(confirmation)
    var revealed = 0, closed = 0
    confirmation.onReveal = { revealed += 1 }
    confirmation.onClose = { closed += 1 }
    for case let button as AnnotateButton in [confirmation.revealButton, confirmation.closeButton] {
        #expect(button.trackingAreas.isEmpty, "no hover tracking on the confirmation's buttons")
        let inside = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = button.convert(NSPoint(x: button.bounds.minX - 20, y: button.bounds.midY), to: nil)
        for release in [outside, inside] {
            var script = [host.mouse(.leftMouseUp, release)]
            button.nextTrackingEvent = { _ in script.isEmpty ? nil : script.removeFirst() }
            button.mouseDown(with: host.mouse(.leftMouseDown, inside))
            #expect(script.isEmpty && !button.isHighlighted)
        }
    }
    #expect(revealed == 1 && closed == 1, "one action each, for the release inside only")
}


// MARK: - Fix round 1 (audit M1, M2)

/// F1 M1: the button leaves its window, the window closes, the button is disabled or hidden mid-press; the release
/// inside that follows runs nothing and leaves no pressed or hover look. A change seen on an empty wait ends the
/// press there.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1PressEndsWhenTheButtonCannotBePressed() {
    let cases: [(String, (Host, AnnotateButton) -> Void)] = [
        ("detached", { host, _ in host.strip.removeFromSuperview() }),
        ("window closed", { host, _ in host.window.close() }),
        ("disabled", { _, b in b.isEnabled = false }),
        ("hidden", { _, b in b.isHidden = true }),
    ]
    for (label, interrupt) in cases {
        for item: AnnotateStripItem in [.arrow, .save] {
            for onEmptyWait in [false, true] {
                let host = Host()
                defer { host.close() }
                if label == "window closed" { host.window.orderBack(nil) }
                let b = host.button(item)
                host.hover(item)
                let centre = host.centreInWindow(item)
                let steps: [NSEvent?] = onEmptyWait ? [nil, host.mouse(.leftMouseUp, centre)]
                    : [host.mouse(.leftMouseDragged, centre), host.mouse(.leftMouseUp, centre)]
                let pulled = host.pressScripted(item, steps, before: { if $0 == (onEmptyWait ? 0 : 1) { interrupt(host, b) } })
                let tag = "\(label) \(item) emptyWait=\(onEmptyWait)"
                #expect(host.log.isEmpty, "\(tag): \(host.log)")
                #expect(!b.isHighlighted, "\(tag): pressed look left")
                if label != "window closed" { #expect(!b.hovered, "\(tag): hover left") }
                if onEmptyWait { #expect(pulled == 1, "\(tag): ended on the empty wait, pulled \(pulled)") }
            }
        }
    }
}

/// F1 M1: a lost mouse-up (the button is physically up, nothing ever queued) ends the press without an action, but only
/// once the button is up: an empty wait while it is still down keeps the press. (fix1b: the release that ended this
/// script is gone: one arriving after the button reads up now falls in the grace and runs the action, see
/// AnnotateButtonMouseUpGraceTests.)
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1LostMouseUpEndsWithoutAction() {
    let host = Host()
    defer { host.close() }
    for item: AnnotateStripItem in [.arrow, .save] {
        let centre = host.centreInWindow(item)
        let steps: [NSEvent?] = [host.mouse(.leftMouseDragged, centre), nil, nil]
        let pulled = host.pressScripted(item, steps, down: { $0 < 3 })
        #expect(pulled == 3, "\(item): kept through the empty wait while down, ended once up; pulled \(pulled)")
        #expect(host.log.isEmpty, "\(item): \(host.log)")
        #expect(!host.button(item).isHighlighted)
    }
}

/// F1 M1: a mouse-up already waiting wins over the physical-button check, and a slow press across several empty
/// waits still gives exactly one action.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1QueuedMouseUpAndSlowPressGiveOneAction() {
    let host = Host()
    defer { host.close() }
    for item: AnnotateStripItem in [.arrow, .save] {
        let centre = host.centreInWindow(item), outside = host.windowPoint(item, dx: -20)
        host.log = []
        var pulled = host.pressScripted(item, [host.mouse(.leftMouseUp, centre)], down: { _ in false })
        #expect(pulled == 1 && host.log.count == 1, "\(item): queued up while physically up: \(host.log)")
        host.log = []
        pulled = host.pressScripted(item, [nil, host.mouse(.leftMouseUp, centre)], down: { $0 < 2 })
        #expect(pulled == 2 && host.log.count == 1, "\(item): up queued after an empty wait: pulled \(pulled), \(host.log)")
        host.log = []
        let slow: [NSEvent?] = [nil, nil, host.mouse(.leftMouseDragged, outside), nil, host.mouse(.leftMouseDragged, centre),
                                nil, host.mouse(.leftMouseUp, centre)]
        pulled = host.pressScripted(item, slow)
        #expect(pulled == slow.count && host.log.count == 1, "\(item): slow press: pulled \(pulled), \(host.log)")
        #expect(!host.button(item).isHighlighted)
    }
}

/// F1 M2: another window on top at the pointer: no hover after a scroll, a re-enable or an enter; uncovered (even
/// with our window inactive, as in this test) the button under the pointer hovers.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1CoveredWindowShowsNoHover() {
    let host = Host(CGSize(width: 1280, height: 480))
    defer { host.close() }
    let ours = host.window.windowNumber
    var top = ours + 1
    for item in AnnotateStripItem.allCases { host.button(item).windowNumberAtPoint = { _ in top } }
    // Re-enable
    host.pointer.location = host.centreInWindow(.undo)
    let undo = host.button(.undo)
    undo.isEnabled = false
    undo.isEnabled = true
    #expect(!undo.hovered, "covered: no hover after a re-enable")
    // Enter
    let arrow = host.button(.arrow)
    host.hover(.arrow)
    #expect(!arrow.hovered, "covered: no hover on an enter")
    // Scroll: the selected tool comes under the pointer
    let clip = host.strip.scrollView.contentView
    clip.scroll(to: NSPoint(x: 0, y: 34))
    host.strip.scrollView.reflectScrolledClipView(clip)
    #expect(AnnotateStripItem.allCases.allSatisfy { !host.button($0).hovered }, "covered: no hover after a scroll")
    // Uncovered
    top = ours
    clip.scroll(to: NSPoint(x: 0, y: 0))
    host.strip.scrollView.reflectScrolledClipView(clip)
    #expect(arrow.hovered, "uncovered: the button under the pointer hovers after a scroll")
    host.pointer.location = host.centreInWindow(.undo)
    undo.isEnabled = false
    undo.isEnabled = true
    #expect(undo.hovered, "uncovered: hover after a re-enable")
}

/// F1 M2: the default topmost-window provider asks the window server.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1DefaultTopWindowProviderAsksTheWindowServer() {
    let host = Host(inject: false)
    defer { host.close() }
    for point in [NSPoint(x: -19990, y: -19990), NSPoint(x: 10, y: 10)] {
        #expect(host.button(.arrow).windowNumberAtPoint(point)
                == NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0), "\(point)")
    }
}
}

// MARK: - Support

/// Drives the button's own loop over `steps` (nil is a wait that timed out empty). `before(i)` runs just before step
/// i is handed over; `down(pulled)` is the physical left button after `pulled` steps (up once the script is spent).
/// Returns how many steps the loop pulled.
extension Host {
    func pressScripted(_ item: AnnotateStripItem, _ steps: [NSEvent?], down: @escaping (Int) -> Bool = { _ in true },
                       before: @escaping (Int) -> Void = { _ in }) -> Int {
        let b = button(item)
        var pulled = 0
        b.leftButtonDown = { pulled < steps.count ? down(pulled) : false }
        b.nextTrackingEvent = { _ in
            guard pulled < steps.count else { return nil }
            before(pulled)
            defer { pulled += 1 }
            return steps[pulled]
        }
        defer {
            b.nextTrackingEvent = { _ in nil }
            b.leftButtonDown = { false }
        }
        b.mouseDown(with: mouse(.leftMouseDown, centreInWindow(item)))
        return pulled
    }
}

extension Host {
    /// Clears every strip button's dirty flag, so a test sees what an op itself invalidates. No displayIfNeeded first:
    /// in an off-screen test window a view stops reporting later invalidations once the window has displayed.
    func clearDirty() {
        for item in AnnotateStripItem.allCases { button(item).needsDisplay = false }
    }
}

private struct StateRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
