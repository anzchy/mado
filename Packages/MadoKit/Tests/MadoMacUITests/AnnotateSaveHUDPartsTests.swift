import AppKit
import Testing
@testable import MadoMacUI

// #1222 (P7-11, EDIT-08): the 存储 HUD's smaller parts the layout tests in AnnotateSaveHUDTests.swift do not reach (the
// coverage audit's list, coverage-20261225-i1222.md): defaults without a title or name, clicks of every kind beside the
// button, hit-testing out of a window, docking in an unflipped container, the shortest names, and the button's pressed
// look, focus ring and accessibility.

@MainActor private final class PartsHost {
    /// An unflipped container (the App's content view is flipped; this one is not).
    final class Plain: NSView {
        var events: [NSEvent.EventType] = []
        override func mouseUp(with event: NSEvent) { events.append(event.type) }
        override func mouseDragged(with event: NSEvent) { events.append(event.type) }
        override func rightMouseDown(with event: NSEvent) { events.append(event.type) }
        override func otherMouseDown(with event: NSEvent) { events.append(event.type) }
    }
    let window: NSWindow
    let container = Plain(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.appearance = NSAppearance(named: .aqua)
    }
    func add(_ hud: AnnotateResultHUD) -> AnnotateResultHUD {
        container.addSubview(hud)
        hud.present(animated: false)
        return hud
    }
    func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                        pressure: 1))
    }
}

@Suite(.serialized) @MainActor struct Issue1222SaveHUDPartsTests {

    /// Without a title or a name the HUD says the catalog's 「已存储为」 with an empty name and keeps its lower width.
    @Test(.timeLimit(.minutes(2))) func issue1222SavedDefaultsWithoutTitleOrName() throws {
        let host = PartsHost()
        defer { host.window.close() }
        let hud = host.add(AnnotateResultHUD(kind: .saved))
        #expect(hud.title == String(localized: "Saved as"))
        #expect(hud.nameField?.stringValue == "")
        #expect(hud.accessibilityLabel() == String(format: String(localized: "Saved as %@"), ""))
        let button = try #require(hud.finderButton)
        #expect(hud.frame.width == max(148, button.frame.width + 48), "\(hud.frame)")
    }

    /// OQ-3: beside the button every kind of click stops at the HUD and reveals nothing.
    @Test(.timeLimit(.minutes(2))) func issue1222EveryClickBesideTheButtonStopsAtTheHUD() throws {
        let host = PartsHost()
        defer { host.window.close() }
        let hud = host.add(AnnotateResultHUD(kind: .saved, fileName: "a-annotated.png"))
        var revealed = 0
        hud.onReveal = { revealed += 1 }
        let beside = hud.convert(CGPoint(x: 6, y: 6), to: nil)
        hud.mouseUp(with: try host.mouse(.leftMouseUp, at: beside))
        hud.mouseDragged(with: try host.mouse(.leftMouseDragged, at: beside))
        hud.rightMouseDown(with: try host.mouse(.rightMouseDown, at: beside))
        hud.otherMouseDown(with: try host.mouse(.otherMouseDown, at: beside))
        #expect(host.container.events.isEmpty && revealed == 0 && hud.superview != nil)
        #expect(host.container.hitTest(host.container.convert(beside, from: nil)) === hud)
    }

    /// A HUD out of any view answers in its own coordinates: the button inside its frame, the HUD elsewhere, nothing
    /// outside.
    @Test(.timeLimit(.minutes(2))) func issue1222HitTestWithoutASuperview() throws {
        let hud = AnnotateResultHUD(kind: .saved, fileName: "a-annotated.png")
        hud.frame = NSRect(x: 0, y: 0, width: 200, height: 180)
        _ = hud.layoutSaved(container: CGSize(width: 1280, height: 800))
        let button = try #require(hud.finderButton)
        #expect(hud.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY)) === button)
        #expect(hud.hitTest(CGPoint(x: 6, y: 6)) === hud)
        #expect(hud.hitTest(CGPoint(x: 500, y: 500)) == nil)
    }

    /// In an unflipped container both kinds dock at the same place on screen (y mirrored); the copied kind has no saved
    /// layout.
    @Test(.timeLimit(.minutes(2))) func issue1222DockInAnUnflippedContainer() throws {
        let host = PartsHost()
        defer { host.window.close() }
        let saved = host.add(AnnotateResultHUD(kind: .saved, fileName: "a-annotated.png"))
        let placed = AnnotateResultHUD.frame(in: host.container.bounds.size, content: saved.frame.size, placement: .annotate)
        #expect(saved.frame.origin.y == host.container.bounds.height - placed.maxY && saved.frame.minX == placed.minX)
        let copied = host.add(AnnotateResultHUD(kind: .copied))
        let square = AnnotateResultHUD.frame(in: host.container.bounds.size)
        #expect(copied.frame.origin.y == host.container.bounds.height - square.maxY)
        #expect(copied.layoutSaved(container: host.container.bounds.size) == copied.bounds.size)
        // Pointer events for the copied kind change nothing (it has no tracking area and no hold).
        copied.mouseMoved(with: try host.mouse(.mouseMoved, at: copied.convert(CGPoint(x: 10, y: 10), to: nil)))
        copied.mouseExited(with: try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        #expect(!copied.isHeld)
    }

    /// r1b (M1): an image area given in an unflipped superview's coordinates (y up) centres the HUD in it, as drawn.
    @Test(.timeLimit(.minutes(2))) func issue1222ImageAreaInAnUnflippedContainer() throws {
        let host = PartsHost()
        defer { host.window.close() }
        let hud = host.add(AnnotateResultHUD(kind: .saved, fileName: "a-annotated.png"))
        hud.placement = .viewer
        let area = CGRect(x: 100, y: 50, width: 600, height: 500)
        hud.imageArea = area
        #expect(abs(hud.frame.midX - area.midX) <= 0.5 && abs(hud.frame.midY - area.midY) <= 0.5, "\(hud.frame)")
        #expect(area.insetBy(dx: 16, dy: 16).contains(hud.frame), "\(hud.frame)")
    }

    /// The shortest names: three characters or fewer are never shortened; four or more keep a start, “…” and an end at
    /// least as long.
    @Test(.timeLimit(.minutes(2))) func issue1222ShortestNamesInTheMiddleRule() {
        let font = NSFont.systemFont(ofSize: 12)
        #expect(AnnotateResultHUD.middleTruncated("abc", font: font, width: 1) == "abc")
        // Nothing fits 1 pt: the fewest kept, two characters, one each side.
        #expect(AnnotateResultHUD.middleTruncated("abcd", font: font, width: 1) == "a…d")
    }

    /// The name's cell draws in its whole bounds.
    @Test(.timeLimit(.minutes(2))) func issue1222NameCellUsesItsWholeBounds() {
        let cell = AnnotateHUDNameCell(textCell: "x")
        let rect = NSRect(x: 0, y: 0, width: 40, height: 16)
        #expect(cell.titleRect(forBounds: rect) == rect && cell.drawingRect(forBounds: rect) == rect)
    }

    /// 在访达中显示: a button for VoiceOver, never decoded from an archive, a rounded focus ring, and a pressed look
    /// (--color-hover-bg over --color-bg).
    @Test(.timeLimit(.minutes(2))) func issue1222FinderButtonLookAndAccessibility() throws {
        let host = PartsHost()
        defer { host.window.close() }
        let hud = host.add(AnnotateResultHUD(kind: .saved, fileName: "a-annotated.png"))
        let button = try #require(hud.button)
        #expect(button.isAccessibilityElement() && button.accessibilityRole() == .button)
        let archive = try NSKeyedArchiver.archivedData(withRootObject: NSNull(), requiringSecureCoding: false)
        let decoder = try NSKeyedUnarchiver(forReadingFrom: archive)
        #expect(AnnotateHUDButton(coder: decoder) == nil, "never decoded from an archive")
        #expect(button.focusRingMaskBounds == button.bounds)
        let mask = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(button.bounds.width),
            pixelsHigh: Int(button.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mask)
        NSColor.black.setFill()
        button.drawFocusRingMask()
        NSGraphicsContext.restoreGraphicsState()
        #expect(mask.colorAt(x: 0, y: 0)?.alphaComponent ?? 1 < 0.5, "rounded corner")
        #expect(mask.colorAt(x: Int(button.bounds.midX), y: Int(button.bounds.midY))?.alphaComponent ?? 0 > 0.5)
        func centre() throws -> NSColor {
            let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
            button.cacheDisplay(in: button.bounds, to: rep)
            return try #require(rep.colorAt(x: 3, y: Int(button.bounds.midY))?.usingColorSpace(.sRGB))
        }
        let rest = try centre()
        button.needsDisplay = false
        button.isHighlighted = true
        #expect(button.needsDisplay, "pressing redraws it")
        let pressed = try centre()
        #expect(abs(rest.redComponent - pressed.redComponent) + abs(rest.greenComponent - pressed.greenComponent)
                + abs(rest.blueComponent - pressed.blueComponent) > 0.01, "\(rest) vs \(pressed)")
    }
}
