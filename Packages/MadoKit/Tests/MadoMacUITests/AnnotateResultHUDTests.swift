import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #1221 (P7-11, EDIT-07, EDIT-08; spec #1218): page 39's Result HUD (`?hud=copied`, `?transparency=reduced`,
// `?contrast=more`, `?motion=reduced`) and the 拷贝 button's busy look (`?busy=copy`), light and dark.
// Oracle: design/prototypes/picsee-browser/states/annotate.html (sha256 9b2c8e84…), CSS lines 142–184, read through
// PinnedDesign; never DesignColor alone, so the render checks do not compare the code with itself.
// Matrix: .claude/tdd-guardian/tests-20261225-i1221.md (cases H1–H9, B1–B5).

private typealias CSSColor = PinnedDesign.Color

/// An opaque `--color-bg` backdrop under the HUD, with a plain view standing in for the overlay.
@MainActor private final class HUDHost {
    final class Backdrop: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                DesignColor.canvasBackground.nsColor.setFill()
                bounds.fill()
            }
        }
    }
    let container: Backdrop
    let below = NSView()
    let window: NSWindow
    var options = AnnotateDisplayOptions()
    var announced: [String] = []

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

    func hud(title: String = "Copied") -> AnnotateResultHUD {
        let hud = AnnotateResultHUD(kind: .copied, title: title)
        // Weak: a HUD from an earlier case can outlive its host and still hear the display-options notification.
        hud.displayOptions = { [weak self] in self?.options ?? AnnotateDisplayOptions() }
        hud.announce = { [weak self] in self?.announced.append($0) }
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

    /// sRGB 0…255 at a top-left container point.
    func pixel(_ rep: NSBitmapImageRep, _ point: CGPoint) -> [Double] {
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        return srgbPixel(rep, Int(point.x * scale), Int(point.y * scale))
    }

    /// The HUD's frame in the container's top-left points, as drawn.
    func frame(_ view: NSView) -> CGRect { container.convert(view.bounds, from: view) }
}

private func near(_ a: [Double], _ b: [Double], _ tolerance: Double = 2) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance }
}
private func rgb(_ c: CSSColor) -> [Double] { [c.red * 255, c.green * 255, c.blue * 255] }
private func mix(_ a: CSSColor, _ weight: Double, over b: [Double]) -> [Double] {
    (0..<3).map { rgb(a)[$0] * weight + b[$0] * (1 - weight) }
}

/// One rule of the pinned annotate.html (PinnedDesign.page checked its SHA first), found by its first line's start and
/// joined up to its closing brace.
private func pinnedRuleLine(_ start: String) throws -> String {
    _ = try PinnedDesign.page("annotate")
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("design/prototypes/picsee-browser/states/annotate.html")
    let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
    let first = try #require(lines.firstIndex { $0.hasPrefix(start) }, "annotate.html line starting \(start)")
    let end = try #require(lines[first...].firstIndex { $0.contains("}") }, "the rule at \(start) closes")
    return lines[first...end].joined(separator: " ")
}

private struct HUDOracle {
    let panel: CSSColor, text: CSSColor, background: CSSColor, controlBorder: CSSColor
    init(dark: Bool) throws {
        let page = try PinnedDesign.page("annotate", appearance: dark ? "dark" : "light")
        panel = try page.color(":root", "--color-panel", viewport: 1280)
        text = try page.color(":root", "--color-text", viewport: 1280)
        background = try page.color(":root", "--color-bg", viewport: 1280)
        controlBorder = try page.color(":root", "--color-control-border", viewport: 1280)
    }
}

@Suite(.serialized) @MainActor struct Issue1221ResultHUDTests {

    /// H1: the rules the native HUD and spinner are built from (annotate.html:142–184). A design change fails here.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDRulesMatchPinnedCSS() throws {
        let page = try PinnedDesign.page("annotate")
        let copied = ".result-hud[data-kind=\"copied\"]"
        #expect(try page.exactDeclaration(copied, "width") == "148px")
        #expect(try page.exactDeclaration(copied, "height") == "148px")
        #expect(try page.exactDeclaration(copied, "pointer-events") == "none")
        #expect(try page.exactDeclaration(".result-hud", "inset") == "16px 80px 16px 16px")
        #expect(try page.exactDeclaration(".result-hud", "gap") == "8px")
        #expect(try page.exactDeclaration(".result-hud", "border-radius") == "var(--radius-popover)")
        #expect(try page.exactDeclaration(".result-hud", "box-shadow") == "var(--shadow-soft)")
        #expect(try page.exactDeclaration(".result-hud", "color") == "var(--color-text)")
        #expect(try page.exactDeclaration(".result-hud", "font-size") == "var(--font-size-ui-lg)")
        #expect(try page.exactDeclaration(".result-hud", "font-weight") == "500")
        // The base rules sit outside the @media overrides, which exactDeclaration would pick (the last rule wins).
        let base = try pinnedRuleLine("  .result-hud {")
        #expect(base.contains("background: color-mix(in srgb, var(--color-panel) 72%, transparent);"), "\(base)")
        #expect(base.contains("backdrop-filter: blur(var(--tool-background-blur)) saturate(var(--tool-background-saturation));"))
        #expect(try page.exactDeclaration(".result-hud .hud-check", "width") == "44px")
        #expect(try page.exactDeclaration(".result-hud .hud-check", "height") == "44px")
        #expect(try page.exactDeclaration("html[data-transparency=\"reduced\"] .result-hud", "background") == "var(--color-panel)")
        #expect(try page.exactDeclaration("html[data-transparency=\"reduced\"] .result-hud", "backdrop-filter") == "none")
        #expect(try page.exactDeclaration("html[data-contrast=\"more\"] .result-hud", "background") == "var(--color-panel)")
        #expect(try page.exactDeclaration("html[data-contrast=\"more\"] .result-hud", "border")
                == "1px solid var(--color-control-border)")
        #expect(try page.exactDeclaration(".spinner", "width") == "12px")
        #expect(try page.exactDeclaration(".spinner", "border") == "1.5px solid currentColor")
        #expect(try page.exactDeclaration(".spinner", "border-right-color") == "transparent")
        #expect(try pinnedRuleLine("  .spinner {").contains("animation: annotate-spin .7s linear infinite;"))
        #expect(try page.exactDeclaration("html[data-motion=\"reduced\"] .spinner", "animation") == "none")
        // Tokens the native values come from.
        #expect(try page.exactDeclaration(":root", "--radius-popover") == "10px")
        #expect(try page.rootToken("--motion-duration-fast") == "150ms")
        #expect(try page.exactDeclaration(":root", "--font-size-ui-lg") == "14px")
        // The native constants follow them.
        #expect(AnnotateResultHUD.side == 148)
        #expect(AnnotateResultHUD.fadeDuration == 0.15)
        #expect(AnnotateResultHUD.Kind.copied.lifetime == 1.2, "header note: the 已拷贝 HUD stays 1.2 s")
    }

    /// H2: centred in the window minus the strip's 64 pt and 16 pt margins; at the smallest window it stays left of the
    /// strip.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDFrameCentredInImageArea() throws {
        #expect(AnnotateResultHUD.frame(in: CGSize(width: 1280, height: 800)) == CGRect(x: 534, y: 326, width: 148, height: 148))
        #expect(AnnotateResultHUD.frame(in: CGSize(width: 1000, height: 600)) == CGRect(x: 394, y: 226, width: 148, height: 148))
        for size in [CGSize(width: 238, height: 168), CGSize(width: 300, height: 200), CGSize(width: 440, height: 360)] {
            let hud = AnnotateResultHUD.frame(in: size), strip = AnnotateStripView.frame(in: size)
            #expect(hud.size == CGSize(width: 148, height: 148), "\(size)")
            #expect(hud.maxX <= size.width - 64, "\(size): \(hud) stays out of the strip's 64 pt")
            #expect(!hud.intersects(strip), "\(size): \(hud) vs strip \(strip)")
            #expect(hud.minX >= 0 && hud.minY >= 0, "\(size): \(hud)")
        }
        // Drawn: the frame the HUD takes in its container, and after a resize.
        let host = HUDHost()
        defer { host.close() }
        let hud = host.hud()
        #expect(host.frame(hud) == CGRect(x: 534, y: 326, width: 148, height: 148), "\(host.frame(hud))")
        host.window.setContentSize(NSSize(width: 1000, height: 600))
        host.container.layoutSubtreeIfNeeded()
        #expect(host.frame(hud) == CGRect(x: 394, y: 226, width: 148, height: 148), "after resize: \(host.frame(hud))")
    }

    /// H3: ✓ 44×44, gap 8, the title 14 pt weight 500 in --color-text, centred; light and dark.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDContentRendered() throws {
        for dark in [false, true] {
            let oracle = try HUDOracle(dark: dark)
            let host = HUDHost(dark: dark)
            defer { host.close() }
            let hud = host.hud()
            let title = try #require(hud.titleField, "the HUD has a title label")
            #expect(title.stringValue == "Copied")
            #expect(title.font?.pointSize == 14)
            let weight = (title.font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
            #expect(weight == NSFont.Weight.medium.rawValue, "weight 500 is .medium: \(String(describing: weight))")
            let titleColor = try #require(title.textColor?.usingColorSpace(.sRGB))
            var resolvedTitle: [Double] = []
            hud.effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = title.textColor!.usingColorSpace(.sRGB)!
                resolvedTitle = [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
            }
            _ = titleColor
            #expect(near(resolvedTitle, rgb(oracle.text), 1), "dark=\(dark) title \(resolvedTitle)")
            // ✓ above the title, gap 8, the pair centred vertically in 148.
            let check = try #require(hud.subviews.first { $0.identifier?.rawValue == "annotate.hud.check" })
            let checkFrame = host.frame(check), titleFrame = host.frame(title), frame = host.frame(hud)
            #expect(checkFrame.size == CGSize(width: 44, height: 44), "\(checkFrame)")
            #expect(abs(titleFrame.minY - checkFrame.maxY - 8) <= 0.5, "gap \(titleFrame.minY - checkFrame.maxY)")
            #expect(abs(checkFrame.midX - frame.midX) <= 0.5 && abs(titleFrame.midX - frame.midX) <= 0.5)
            let top = checkFrame.minY - frame.minY, bottom = frame.maxY - titleFrame.maxY
            #expect(abs(top - bottom) <= 1, "centred: top \(top) bottom \(bottom)")
            // The ✓ stroke is drawn in --color-text: the path's corner point m5 12 4.5 4.5 (9.5, 16.5 of 24).
            let rep = try host.render()
            let s = 44.0 / 24
            let corner = CGPoint(x: checkFrame.minX + 9.5 * s, y: checkFrame.minY + 16.5 * s)
            #expect(near(host.pixel(rep, corner), rgb(oracle.text), 40), "dark=\(dark) ✓ \(host.pixel(rep, corner))")
            hud.removeFromSuperview()
        }
    }

    /// H4: 72% --color-panel over the platform blur, --radius-popover, --shadow-soft; reduced transparency is opaque
    /// with no blur; Increase Contrast is opaque with a 1 pt --color-control-border; light and dark.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDBackgroundFollowsDisplayOptions() throws {
        for dark in [false, true] {
            let oracle = try HUDOracle(dark: dark)
            let host = HUDHost(dark: dark)
            defer { host.close() }
            let hud = host.hud()
            #expect(hud.showsBlur, "dark=\(dark): the platform blur under the tint")
            #expect(abs(hud.tintAlpha - 0.72) < 0.001, "dark=\(dark): tint \(hud.tintAlpha)")
            #expect(hud.layer?.cornerRadius == 10)
            #expect(hud.borderWidth == 0)
            // ?transparency=reduced, rendered: opaque panel, no blur.
            host.options = AnnotateDisplayOptions(reduceTransparency: true)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            #expect(!hud.showsBlur && hud.tintAlpha == 1 && hud.borderWidth == 0, "dark=\(dark) reduced transparency")
            var rep = try host.render()
            let inside = CGPoint(x: host.frame(hud).minX + 14, y: host.frame(hud).midY)
            #expect(near(host.pixel(rep, inside), rgb(oracle.panel)), "dark=\(dark) opaque panel \(host.pixel(rep, inside))")
            // ?contrast=more: opaque, 1 pt --color-control-border.
            host.options = AnnotateDisplayOptions(increaseContrast: true)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            #expect(!hud.showsBlur && hud.tintAlpha == 1 && hud.borderWidth == 1, "dark=\(dark) increase contrast")
            rep = try host.render()
            #expect(near(host.pixel(rep, inside), rgb(oracle.panel)), "dark=\(dark) contrast panel")
            let edge = CGPoint(x: host.frame(hud).minX + 0.5, y: host.frame(hud).midY)
            let expectedEdge = mix(oracle.controlBorder, oracle.controlBorder.alpha, over: rgb(oracle.panel))
            #expect(near(host.pixel(rep, edge), expectedEdge, 24), "dark=\(dark) border \(host.pixel(rep, edge)) vs \(expectedEdge)")
            // Back to the default: the look follows again.
            host.options = AnnotateDisplayOptions()
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            #expect(hud.showsBlur && abs(hud.tintAlpha - 0.72) < 0.001 && hud.borderWidth == 0)
        }
    }

    /// H5: light/dark changes while shown: the opaque panel follows the appearance.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDFollowsAppearanceWhileShown() throws {
        let host = HUDHost(dark: false)
        defer { host.close() }
        host.options = AnnotateDisplayOptions(reduceTransparency: true)
        let hud = host.hud()
        let inside = CGPoint(x: host.frame(hud).minX + 14, y: host.frame(hud).midY)
        #expect(near(host.pixel(try host.render(), inside), rgb(try HUDOracle(dark: false).panel)))
        host.container.appearance = NSAppearance(named: .darkAqua)
        let darkPixel = host.pixel(try host.render(), inside)
        #expect(near(darkPixel, rgb(try HUDOracle(dark: true).panel)), "dark after the switch: \(darkPixel)")
    }

    /// H6: pointer-events none and no focus: a click through the HUD reaches the view under it.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDPassesClicksAndNeverTakesFocus() throws {
        let host = HUDHost()
        defer { host.close() }
        let hud = host.hud()
        let centre = NSPoint(x: host.frame(hud).midX, y: host.frame(hud).midY)
        let hit = host.container.hitTest(host.container.convert(centre, to: host.container.superview))
        #expect(hit === host.below, "the click goes to the overlay under the HUD: \(String(describing: hit))")
        #expect(!hud.acceptsFirstResponder)
        #expect(hud.subviews.allSatisfy { !$0.acceptsFirstResponder })
        #expect(!host.window.makeFirstResponder(hud) || host.window.firstResponder !== hud)
    }

    /// H7: VoiceOver hears 「已拷贝」 once per HUD; the HUD reads as a status with the title.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDAnnouncesOnce() throws {
        let host = HUDHost()
        defer { host.close() }
        let hud = host.hud(title: "已拷贝")
        #expect(host.announced == ["已拷贝"])
        hud.present(animated: false)
        #expect(host.announced == ["已拷贝"], "presenting again does not announce again")
        #expect(hud.accessibilityLabel() == "已拷贝")
        #expect(hud.isAccessibilityElement())
    }

    /// H8: the HUD only fades (--motion-duration-fast); it never scales or moves, with or without reduced motion.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDOnlyFades() throws {
        for reduced in [false, true] {
            let host = HUDHost()
            defer { host.close() }
            host.options = AnnotateDisplayOptions(reduceMotion: reduced)
            let hud = AnnotateResultHUD(kind: .copied, title: "Copied")
            hud.displayOptions = { [weak host] in host?.options ?? AnnotateDisplayOptions() }
            host.container.addSubview(hud)
            let before = host.frame(hud)
            hud.present(animated: true)
            #expect(host.frame(hud) == before && before == CGRect(x: 534, y: 326, width: 148, height: 148), "reduced=\(reduced)")
            #expect(hud.layer.map { CATransform3DIsIdentity($0.transform) } ?? true, "no scale")
            #expect(hud.lastFadeDuration == AnnotateResultHUD.fadeDuration, "fades in over 150 ms, reduced=\(reduced)")
            hud.dismiss(animated: true)
            #expect(host.frame(hud) == before || hud.superview == nil)
            #expect(hud.lastFadeDuration == AnnotateResultHUD.fadeDuration)
        }
    }

    /// H9: a dismissal without animation removes the HUD at once.
    @Test(.timeLimit(.minutes(2))) func issue1221HUDDismissRemovesAtOnce() throws {
        let host = HUDHost()
        defer { host.close() }
        let hud = host.hud()
        hud.dismiss(animated: false)
        #expect(hud.superview == nil)
    }
}

// MARK: - Busy 拷贝 button (`?busy=copy`)

@MainActor private final class StripHost {
    let strip = AnnotateStripView(frame: .zero)
    let container: HUDHost.Backdrop
    let window: NSWindow
    var options = AnnotateDisplayOptions()

    init(dark: Bool = false) {
        _ = NSApplication.shared
        container = HUDHost.Backdrop(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        strip.displayOptions = { [weak self] in self?.options ?? AnnotateDisplayOptions() }
        container.addSubview(strip)
        strip.update(Self.state(busy: nil))
    }
    static func state(busy: AnnotateBusyAction?) -> AnnotateStripState {
        AnnotateStripState(tool: .rectangle, canUndo: true, canRedo: true, canSave: true, canCopy: true, busy: busy)
    }
    var copy: AnnotateButton { strip.button(.copy) as! AnnotateButton }
    func close() { window.close() }
    func render() throws -> NSBitmapImageRep {
        let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        rep.setProperty(.colorSyncProfileData, withValue: NSColorSpace.sRGB.iccProfileData)
        container.cacheDisplay(in: container.bounds, to: rep)
        return rep
    }
    func pixel(_ rep: NSBitmapImageRep, _ point: CGPoint, in view: NSView) -> [Double] {
        let p = container.convert(point, from: view)
        let scale = CGFloat(rep.pixelsWide) / container.bounds.width
        return srgbPixel(rep, Int(p.x * scale), Int(p.y * scale))
    }
}

@Suite(.serialized) @MainActor struct Issue1221BusyButtonTests {

    /// B1: `?busy=copy`: a 12 pt ring, 1.5 pt, one quarter open, in the button's own colour, in place of the label;
    /// the button keeps 40×26 and every other button keeps its look; the accessible name is 「正在拷贝」/“Copying”.
    @Test(.timeLimit(.minutes(2))) func issue1221BusyCopyShowsSpinnerInPlaceOfLabel() throws {
        for dark in [false, true] {
            let oracle = try HUDOracle(dark: dark)
            let host = StripHost(dark: dark)
            defer { host.close() }
            let restFrames = AnnotateStripItem.allCases.map { host.strip.button($0).frame }
            let restLabel = host.copy.accessibilityLabel()
            #expect(host.copy.spinner == nil)
            host.strip.update(StripHost.state(busy: .copy))
            let spinner = try #require(host.copy.spinner, "dark=\(dark): busy shows a spinner")
            #expect(host.copy.frame.size == CGSize(width: 40, height: 26))
            #expect(AnnotateStripItem.allCases.map { host.strip.button($0).frame } == restFrames, "no frame changes")
            #expect(spinner.frame.size == CGSize(width: 12, height: 12))
            #expect(abs(spinner.frame.midX - host.copy.bounds.midX) <= 0.5 && abs(spinner.frame.midY - host.copy.bounds.midY) <= 0.5)
            #expect(host.copy.accessibilityLabel() == "Copying", "the busy name (catalog: 正在拷贝)")
            #expect(host.copy.isEnabled, "the button keeps its look (OQ-3)")
            for item in [AnnotateStripItem.save, .done] { #expect(host.strip.button(item).isEnabled) }
            // Rendered: the ring on the left, top and bottom in --color-text; the right quarter open; no label.
            let rep = try host.render()
            let s = spinner.frame
            let ring = [CGPoint(x: s.minX + 0.75, y: s.midY), CGPoint(x: s.midX, y: s.minY + 0.75), CGPoint(x: s.midX, y: s.maxY - 0.75)]
            for point in ring {
                #expect(near(host.pixel(rep, point, in: host.copy), rgb(oracle.text), 70),
                        "dark=\(dark) ring at \(point): \(host.pixel(rep, point, in: host.copy))")
            }
            let open = CGPoint(x: s.maxX - 0.75, y: s.midY)
            #expect(near(host.pixel(rep, open, in: host.copy), rgb(oracle.background), 30),
                    "dark=\(dark) open quarter: \(host.pixel(rep, open, in: host.copy))")
            // Done: the label and the name come back; no spinner.
            host.strip.update(StripHost.state(busy: nil))
            #expect(host.copy.spinner == nil)
            #expect(host.copy.accessibilityLabel() == restLabel)
            #expect(AnnotateStripItem.allCases.map { host.strip.button($0).frame } == restFrames)
        }
    }

    /// B2: 0.7 s per turn; under reduced motion the ring stands still and stays visible; a change while busy follows.
    @Test(.timeLimit(.minutes(2))) func issue1221SpinnerTurnsUnlessReducedMotion() throws {
        let host = StripHost()
        defer { host.close() }
        host.strip.update(StripHost.state(busy: .copy))
        let spinner = try #require(host.copy.spinner)
        let spin = try #require(annotateSpin(spinner) as? CABasicAnimation, "turning")
        #expect(spin.duration == 0.7 && spin.repeatCount == .infinity && spin.keyPath == "transform.rotation.z")
        host.options = AnnotateDisplayOptions(reduceMotion: true)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(annotateSpin(spinner) == nil, "reduced motion stops it")
        #expect(host.copy.spinner === spinner && !spinner.isHidden, "and it is still shown")
        host.strip.update(StripHost.state(busy: nil))
        host.strip.update(StripHost.state(busy: .copy))
        #expect(annotateSpin(host.copy.spinner) == nil, "a new busy state starts still")
    }

    /// B3 (fix2, device smoke i1221-smoke-1225c): in a real window, laid out and displayed and laid out again, the
    /// turning ring's centre stays on the button's centre at 0°, 90°, 180° and 270° of its turn (within 0.5 pt), and the
    /// whole ring stays inside the button, in light and dark and across a Reduce Motion change while busy. The turning
    /// layer is whichever layer under the spinner carries the "annotate.spin" animation; it is measured under the
    /// animation's rotation in the button's own layer coordinates.
    @Test(.timeLimit(.minutes(2))) func issue1221SpinnerTurnsAboutTheButtonCentre() throws {
        for dark in [false, true] {
            let host = StripHost(dark: dark)
            defer { host.close() }
            host.window.orderFrontRegardless()
            func settle() {
                host.container.layoutSubtreeIfNeeded()
                host.window.displayIfNeeded()
                host.window.display()
            }
            settle()
            host.strip.update(StripHost.state(busy: .copy))
            settle()
            // The button and its spinner are laid out again: the window grows and shrinks.
            for height in [820.0, 800.0] {
                host.window.setContentSize(NSSize(width: 1280, height: height))
                settle()
            }
            try expectRingCentred(host, "dark=\(dark)")
            // Reduce Motion on and off again during the copy.
            host.options = AnnotateDisplayOptions(reduceMotion: true)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            settle()
            host.options = AnnotateDisplayOptions()
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            settle()
            try expectRingCentred(host, "dark=\(dark) after Reduce Motion off")
        }
    }

    /// B4 (fix2): the ring turns clockwise on screen, as the mockup's `rotate(360deg)`: a small step of the animation's
    /// own direction moves the ring's rightmost point down in the window (window coordinates run up).
    @Test(.timeLimit(.minutes(2))) func issue1221SpinnerTurnsClockwise() throws {
        let host = StripHost()
        defer { host.close() }
        host.window.orderFrontRegardless()
        host.strip.update(StripHost.state(busy: .copy))
        host.container.layoutSubtreeIfNeeded()
        host.window.display()
        let spin = try #require(annotateSpin(host.copy.spinner) as? CABasicAnimation, "turning")
        let ring = try #require(annotateSpinLayer(host.copy.spinner), "a layer turns")
        let content = try #require(host.window.contentView)
        let root = try #require(content.layer)
        // The content view's layer shares its view's coordinates; AppKit then takes them to the window's, which run up.
        func inWindow(_ point: CGPoint) -> CGPoint { content.convert(root.convert(point, from: ring), to: nil) }
        let toValue = try #require(spin.toValue as? Double)
        let right = CGPoint(x: ring.bounds.maxX, y: ring.bounds.midY)
        let before = inWindow(right)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.transform = CATransform3DMakeRotation(toValue.sign == .minus ? -0.2 : 0.2, 0, 0, 1)
        CATransaction.commit()
        let after = inWindow(right)
        ring.transform = CATransform3DIdentity
        #expect(after.y < before.y, "clockwise: the right point moves down on screen (\(before) → \(after))")
    }

    private func expectRingCentred(_ host: StripHost, _ what: String) throws {
        let button = try #require(host.copy.layer, "\(what): the button is layer-backed")
        let spinner = try #require(host.copy.spinner?.layer, "\(what): busy shows a spinner")
        func turning(_ layer: CALayer) -> CALayer? {
            if layer.animation(forKey: "annotate.spin") != nil { return layer }
            return (layer.sublayers ?? []).lazy.compactMap(turning).first
        }
        let ring = try #require(turning(spinner), "\(what): a layer turns")
        let centre = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
        let saved = ring.transform
        defer {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            ring.transform = saved
            CATransaction.commit()
        }
        for degrees in [0.0, 90, 180, 270] {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            ring.transform = CATransform3DMakeRotation(degrees * .pi / 180, 0, 0, 1)
            CATransaction.commit()
            let b = ring.bounds
            let mid = button.convert(CGPoint(x: b.midX, y: b.midY), from: ring)
            #expect(abs(mid.x - centre.x) <= 0.5 && abs(mid.y - centre.y) <= 0.5,
                    "\(what) at \(degrees)°: ring centre \(mid), button centre \(centre)")
            let corners = [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY),
                           CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)].map { button.convert($0, from: ring) }
            #expect(corners.allSatisfy { button.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) },
                    "\(what) at \(degrees)°: the ring stays inside the button: \(corners)")
        }
    }
}

/// #1221 fix2: the "annotate.spin" turn anywhere in the spinner's layer tree (its own layer or one beneath it); nil when
/// nothing turns.
@MainActor func annotateSpin(_ spinner: NSView?) -> CAAnimation? {
    func find(_ layer: CALayer) -> CAAnimation? {
        if let spin = layer.animation(forKey: "annotate.spin") { return spin }
        return (layer.sublayers ?? []).lazy.compactMap(find).first
    }
    guard let layer = spinner?.layer else { return nil }
    return find(layer)
}

/// #1221 fix2: the layer that carries the "annotate.spin" turn in the spinner's layer tree; nil when nothing turns. Reads
/// only layers, so this file also builds against the spinner before fix2 (the replay of i1221-FIX2-WI-1).
@MainActor func annotateSpinLayer(_ spinner: NSView?) -> CALayer? {
    func find(_ layer: CALayer) -> CALayer? {
        if layer.animation(forKey: "annotate.spin") != nil { return layer }
        return (layer.sublayers ?? []).lazy.compactMap(find).first
    }
    guard let layer = spinner?.layer else { return nil }
    return find(layer)
}
