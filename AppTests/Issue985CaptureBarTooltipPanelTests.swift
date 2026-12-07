import AppKit
import Testing
import MadoApplication
import MadoMacUI

// #985 (CAP-01): the real tooltip panel. It is laid out and moved with `prepare(_:at:)` and never ordered on screen
// here; showing it on screen with another app in front is the delegator's device check. Design: state 37,
// capture-bar.html `.tooltip` (padding 3 × 8, radius `inner`, `--color-panel`, `--font-size-ui-sm`) and its `kbd`
// (8 pt after the name, monospaced, `--color-muted`).

private typealias Content985 = CaptureBarTooltip.Content

@MainActor private func label(_ id: String, in panel: CaptureBarTooltipPanel) -> NSTextField? {
    panel.contentView?.subviews.first { $0.identifier?.rawValue == id } as? NSTextField
}

/// The colour's sRGB components (0…255) as drawn under the appearance.
@MainActor private func rgb(_ color: NSColor?, _ appearance: NSAppearance.Name) -> [CGFloat] {
    var result: [CGFloat] = []
    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
        if let c = color?.usingColorSpace(.sRGB) {
            result = [c.redComponent, c.greenComponent, c.blueComponent].map { ($0 * 255 * 100).rounded() / 100 }
        }
    }
    return result
}

@MainActor private func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: font]).width
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985PanelIsBorderlessNonActivatingAndNeverKey() {
    let panel = CaptureBarTooltipPanel()
    #expect(panel.styleMask == [.nonactivatingPanel])  // `.borderless` is the empty set
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
    #expect(panel.ignoresMouseEvents)
    #expect(panel.level == .screenSaver)
    #expect(!panel.hidesOnDeactivate)
    #expect(!panel.isOpaque)
    #expect(panel.hasShadow)
    var behaviour: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    if #available(macOS 26, *) { behaviour.insert(.canJoinAllApplications) }
    #expect(panel.collectionBehavior == behaviour)
    #expect(panel.contentView?.isAccessibilityElement() == false)
    #expect(label("capture.tooltip.name", in: panel)?.isAccessibilityElement() == false)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["en", "zh-Hans"])
func issue985PanelLayoutPlacesNameAndShortcutWithPadding(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let region = try #require(catalog["Region Capture"])
    let text = try #require(catalog["Capture and Recognise Text"])
    let panel = CaptureBarTooltipPanel()
    for content in [Content985(name: region, shortcut: "⌃⌥1"), Content985(name: region, shortcut: nil),
                    Content985(name: text + text + text, shortcut: "⌃⇧⌘4")] {
        panel.prepare(content, at: .zero)
        let name = try #require(label("capture.tooltip.name", in: panel))
        let keys = try #require(label("capture.tooltip.shortcut", in: panel))
        let message = Comment(rawValue: "\(locale) \(content)")
        #expect(name.stringValue == content.name, message)
        #expect(name.frame.minX == 8, message)
        #expect(name.frame.width >= textWidth(content.name, DesignMetrics.font("uiSmall")), message)
        let size = panel.frame.size
        if let shortcut = content.shortcut {
            #expect(!keys.isHidden, message)
            #expect(keys.stringValue == shortcut, message)
            #expect(keys.frame.minX == name.frame.maxX + 8, message)
            #expect(size.width == keys.frame.maxX + 8, message)
            #expect(keys.frame.width >= textWidth(shortcut, DesignMetrics.font("uiSmall", monospaced: true)), message)
            #expect(size.height == 3 + max(name.frame.height, keys.frame.height) + 3, message)
            #expect(keys.frame.minY >= 3 && keys.frame.maxY <= size.height - 3, message)
        } else {
            #expect(keys.isHidden, message)
            #expect(size.width == name.frame.maxX + 8, message)
            #expect(size.height == 3 + name.frame.height + 3, message)
        }
        #expect(name.frame.minY >= 3 && name.frame.maxY <= size.height - 3, message)
        #expect(size == panel.size(for: content), message)
    }
}

/// SplitMix64, seeded, so a failing content can be replayed from its seed and index.
private struct Issue985PanelRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985PanelSizeIsMonotoneInContentAndEqualsPreparedFrame() {
    var random = Issue985PanelRandom(seed: 0x985_0020)
    let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ区域截图窗口全屏识别文字表格打开收起到菜单栏更多")
    let keys = Array("⌃⌥⌘⇧0123456789")
    let panel = CaptureBarTooltipPanel()
    var heights: Set<CGFloat> = []
    for index in 0..<60 {
        let name = String((0..<Int.random(in: 1...24, using: &random)).map { _ in letters.randomElement(using: &random)! })
        let suffix = String((0..<Int.random(in: 1...6, using: &random)).map { _ in letters.randomElement(using: &random)! })
        let shortcut: String? = Bool.random(using: &random)
            ? String((0..<Int.random(in: 1...5, using: &random)).map { _ in keys.randomElement(using: &random)! }) : nil
        let content = Content985(name: name, shortcut: shortcut)
        let origin = CGPoint(x: CGFloat(Int.random(in: -2000...2000, using: &random)),
                             y: CGFloat(Int.random(in: -1000...1000, using: &random)))
        let message = Comment(rawValue: "seed 0x985_0020 index \(index) \(content)")
        panel.prepare(content, at: origin)
        #expect(panel.frame == CGRect(origin: origin, size: panel.size(for: content)), message)
        #expect(panel.size(for: content) == panel.size(for: content), message)
        #expect(panel.size(for: Content985(name: name + suffix, shortcut: shortcut)).width
                >= panel.size(for: content).width, message)
        let bare = Content985(name: name, shortcut: nil)
        if let shortcut {
            #expect(panel.size(for: content).width >= panel.size(for: bare).width + 8
                    + textWidth(shortcut, DesignMetrics.font("uiSmall", monospaced: true)), message)
            // A tooltip without a shortcut after one with: no stale shortcut, no stale width.
            panel.prepare(bare, at: origin)
            #expect(panel.frame == CGRect(origin: origin, size: panel.size(for: bare)), message)
            #expect(label("capture.tooltip.shortcut", in: panel)?.isHidden == true, message)
        }
        heights.insert(panel.size(for: content).height)
    }
    #expect(heights.count == 1, "one line, one height: \(heights)")
    #expect(heights.first ?? 0 > 6)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985PanelUsesTokenFontsAndColorsInLightAndDark() throws {
    let panel = CaptureBarTooltipPanel()
    panel.prepare(Content985(name: "Region Capture", shortcut: "⌃⌥1"), at: .zero)
    let name = try #require(label("capture.tooltip.name", in: panel))
    let keys = try #require(label("capture.tooltip.shortcut", in: panel))
    let background = try #require(panel.contentView as? CaptureBarTooltipBackground)
    #expect(name.font == DesignMetrics.font("uiSmall"))
    #expect(keys.font == DesignMetrics.font("uiSmall", monospaced: true))
    #expect(background.layer?.cornerRadius == 4)
    #expect(background.layer?.cornerRadius == CGFloat(DesignMetrics.radii["inner"]!))
    // --color-panel #ffffff / #141821, --color-text #1a1a1a / #e5e7eb, --color-muted #6b7280 / #9aa4b2.
    #expect(rgb(background.fill, .aqua) == [255, 255, 255])
    #expect(rgb(background.fill, .darkAqua) == [20, 24, 33])
    #expect(rgb(name.textColor, .aqua) == [26, 26, 26])
    #expect(rgb(name.textColor, .darkAqua) == [229, 231, 235])
    #expect(rgb(keys.textColor, .aqua) == [107, 114, 128])
    #expect(rgb(keys.textColor, .darkAqua) == [154, 164, 178])
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        #expect(rgb(background.fill, appearance) == rgb(DesignColor.popoverBackground.nsColor, appearance))
        #expect(rgb(name.textColor, appearance) == rgb(DesignColor.textPrimary.nsColor, appearance))
        #expect(rgb(keys.textColor, appearance) == rgb(DesignColor.textSecondary.nsColor, appearance))
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985PanelPrepareStaysOffScreenAndHideIsSafeTwice() {
    let active = NSApp.isActive
    let panel = CaptureBarTooltipPanel()
    let first = Content985(name: "Region Capture", shortcut: "⌃⌥1")
    panel.prepare(first, at: CGPoint(x: 200, y: 300))
    #expect(panel.frame.origin == CGPoint(x: 200, y: 300))
    #expect(panel.frame.size == panel.size(for: first))
    #expect(panel.frame.width > 16)
    #expect(!panel.isVisible)
    #expect(!panel.isKeyWindow)
    panel.hide()
    panel.hide()
    #expect(!panel.isVisible)
    let second = Content985(name: "More", shortcut: nil)
    panel.prepare(second, at: CGPoint(x: 10, y: 20))
    #expect(panel.frame == CGRect(origin: CGPoint(x: 10, y: 20), size: panel.size(for: second)))
    #expect(panel.frame.width < panel.size(for: first).width)
    #expect(NSApp.isActive == active)
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985BarUsesTheRealPanelByDefault() {
    let bar = CaptureBarView(captureAction: {})
    #expect(bar.tooltipPresenter is CaptureBarTooltipPanel)
    let other = CaptureBarView(captureAction: {})
    let mine = ObjectIdentifier(bar.tooltipPresenter)
    let theirs = ObjectIdentifier(other.tooltipPresenter)
    #expect(mine != theirs, "one panel per bar")
}

/// The real panel, prepared but never ordered on screen.
@MainActor private final class PreparingPresenter: CaptureBarTooltipPresenting {
    let panel = CaptureBarTooltipPanel()
    func size(for content: Content985) -> CGSize { panel.size(for: content) }
    func show(_ content: Content985, at origin: CGPoint) { panel.prepare(content, at: origin) }
    func hide() { panel.hide() }
}

@MainActor private final class Timers985 {
    var all: [ManualTimer] = []
}

@MainActor private final class ManualTimer: CaptureBarTooltipTimer {
    var work: (@MainActor () -> Void)?
    func cancel() { work = nil }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue985BarWithTheRealPanelPreparesTheTooltipAtTheModelOrigin() throws {
    for (barY, expectedY) in [(CGFloat(700), nil), (10, CGFloat(56))] as [(CGFloat, CGFloat?)] {
        let presenter = PreparingPresenter()
        let timers = Timers985()
        let host = NSPanel(contentRect: NSRect(x: 400, y: barY, width: 333, height: 40),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let bar = CaptureBarView(captureAction: {}, shortcuts: ["capture.region": "⌃⌥1"],
                                 tooltipPresenter: presenter,
                                 tooltipScheduler: { _, work in
                                     let timer = ManualTimer()
                                     timer.work = work
                                     timers.all.append(timer)
                                     return timer
                                 },
                                 visibleFrames: { [CGRect(x: 0, y: 0, width: 1440, height: 875)] })
        host.contentView = bar
        let area = try #require(bar.trackingAreas.first { $0.userInfo?["id"] as? String == "capture.region" })
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: 55, y: 20),
                                                        modifierFlags: [], timestamp: 0,
                                                        windowNumber: host.windowNumber, context: nil,
                                                        eventNumber: 0, trackingNumber: 0, userData: nil))
        try #require(area.owner as? NSResponder).mouseEntered(with: event)
        for timer in timers.all { timer.work?() }
        let content = Content985(name: "Region Capture", shortcut: "⌃⌥1")
        #expect(label("capture.tooltip.name", in: presenter.panel)?.stringValue == "Region Capture")
        #expect(label("capture.tooltip.shortcut", in: presenter.panel)?.stringValue == "⌃⌥1")
        let size = presenter.panel.size(for: content)
        #expect(size.width > 0 && size.height > 0)
        #expect(presenter.panel.frame == CGRect(x: 438, y: expectedY ?? (704 - 10 - size.height),
                                                width: size.width, height: size.height), "bar at y \(barY)")
        #expect(!presenter.panel.isVisible)
        bar.hideTooltip()
        #expect(!presenter.panel.isVisible)
    }
}

// Coverage audit (#985): the colour the layer is given when AppKit redraws it, in light and dark.
@MainActor @Test(.timeLimit(.minutes(3))) func issue985TooltipBackgroundLayerTakesThePanelColour() throws {
    let background = CaptureBarTooltipBackground()
    #expect(background.wantsUpdateLayer)
    for (appearance, expected) in [(NSAppearance.Name.aqua, [CGFloat(255), 255, 255]), (.darkAqua, [20, 24, 33])] {
        var drawn: [CGFloat] = []
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            background.updateLayer()
            if let cg = background.layer?.backgroundColor, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) {
                drawn = [c.redComponent, c.greenComponent, c.blueComponent].map { ($0 * 255 * 100).rounded() / 100 }
            }
        }
        #expect(drawn == expected, "\(appearance.rawValue)")
    }
}
