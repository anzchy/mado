import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #1220 fix1b (delegator review M1b): when an empty wait finds the left button up, the press loop keeps waiting for
// the mouse-up for a short grace (`mouseUpGrace`, default 0.25 s = 5 slices of 0.05 s) before it gives up:
// `NSEvent.pressedMouseButtons` is current state, so an ordinary release can read "up" while its mouse-up is still on
// its way to the window's queue. Everything is scripted: an empty wait is a nil from `nextTrackingEvent`, and the
// physical button is read per wait, so no test depends on real time.

@MainActor private final class GraceHost {
    let strip = AnnotateStripView(frame: .zero)
    let window: NSWindow
    var log: [AnnotateStripAction] = []
    var pointer: NSPoint?
    private var timestamp = ProcessInfo.processInfo.systemUptime

    init() {
        _ = NSApplication.shared
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.addSubview(strip)
        strip.update(AnnotateStripState(tool: .rectangle, canUndo: true, canRedo: true, canSave: true, canCopy: true))
        strip.onAction = { [weak self] in self?.log.append($0) }
        for item in AnnotateStripItem.allCases {
            button(item).pointerLocation = { [weak self] in self?.pointer }
            button(item).windowNumberAtPoint = { [weak window] _ in window?.windowNumber ?? -1 }
        }
        container.layoutSubtreeIfNeeded()
    }

    func close() { window.close() }
    func button(_ item: AnnotateStripItem) -> AnnotateButton { strip.button(item) as! AnnotateButton }
    func centre(_ item: AnnotateStripItem) -> NSPoint {
        let b = button(item).bounds
        return button(item).convert(NSPoint(x: b.midX, y: b.midY), to: nil)
    }
    func outside(_ item: AnnotateStripItem) -> NSPoint {
        let b = button(item).bounds
        return button(item).convert(NSPoint(x: b.minX - 20, y: b.midY), to: nil)
    }
    func mouse(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
        timestamp += 0.01
        return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: timestamp,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                  pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// Presses `item` at its centre and hands the loop `steps` one per wait (nil = a wait that came back empty; past
    /// the end every wait is empty). `down(i)` is the physical left button as read after wait `i` (0-based) came back
    /// empty; `before(i)` runs just before wait `i`. Returns how many waits the loop made, capped at 1000.
    func press(_ item: AnnotateStripItem, _ steps: [NSEvent?], down: @escaping (Int) -> Bool = { _ in false },
               before: @escaping (Int) -> Void = { _ in }) -> Int {
        let b = button(item)
        var waits = 0
        b.leftButtonDown = { down(waits - 1) }
        b.nextTrackingEvent = { _ in
            guard waits < 1000 else { return self.mouse(.leftMouseUp, self.outside(item)) }
            before(waits)
            defer { waits += 1 }
            return waits < steps.count ? steps[waits] : nil
        }
        defer {
            b.nextTrackingEvent = { _ in nil }
            b.leftButtonDown = { false }
        }
        b.mouseDown(with: mouse(.leftMouseDown, centre(item)))
        return waits
    }
}

private let items: [AnnotateStripItem] = [.arrow, .save]
private func empties(_ n: Int) -> [NSEvent?] { [NSEvent?](repeating: nil, count: n) }

@Suite(.serialized) struct AnnotateButtonMouseUpGraceTests {

/// The button reads up on an empty wait, then the mouse-up arrives inside the grace: exactly one action, at the
/// first wait after the button was read up and at the last one (the 5th).
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1bMouseUpInTheGraceGivesOneAction() {
    let host = GraceHost()
    defer { host.close() }
    for item in items {
        for gap in [1, 5] {
            host.log = []
            host.pointer = host.centre(item)
            let steps = [host.mouse(.leftMouseDragged, host.centre(item))] + empties(gap)
                + [host.mouse(.leftMouseUp, host.centre(item))]
            let waits = host.press(item, steps)
            #expect(waits == steps.count, "\(item) gap \(gap): the release was pulled; waits \(waits)")
            #expect(host.log.count == 1, "\(item) gap \(gap): one action, got \(host.log)")
            #expect(!host.button(item).isHighlighted, "\(item) gap \(gap): pressed look left")
        }
    }
}

/// The same, released outside: no action, and the hover the drag inside set is gone once the pointer is outside.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1bMouseUpOutsideInTheGraceGivesNone() {
    let host = GraceHost()
    defer { host.close() }
    for item in items {
        host.log = []
        host.pointer = host.outside(item)
        let steps = [host.mouse(.leftMouseDragged, host.centre(item))] + empties(2)
            + [host.mouse(.leftMouseUp, host.outside(item))]
        let waits = host.press(item, steps)
        #expect(waits == steps.count, "\(item): the release was pulled; waits \(waits)")
        #expect(host.log.isEmpty, "\(item): \(host.log)")
        #expect(!host.button(item).isHighlighted && !host.button(item).hovered, "\(item): pressed or hover look left")
    }
}

/// The button reads up and the mouse-up never comes: the press ends without an action after the grace, a bounded
/// number of waits (the empty wait that read up plus 0.25 s / 0.05 s = 5 more; with a 0.1 s grace, 2 more). A release
/// one wait past the grace is never pulled. No pressed or hover look is left.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1bLostMouseUpEndsAfterTheGrace() {
    let host = GraceHost()
    defer { host.close() }
    for item in items {
        let b = host.button(item)
        let drag = host.mouse(.leftMouseDragged, host.centre(item))
        for (grace, extra) in [(0.25, 5), (0.1, 2)] {
            host.log = []
            host.pointer = nil
            b.mouseUpGrace = grace
            defer { b.mouseUpGrace = 0.25 }
            let waits = host.press(item, [drag])
            #expect(waits == 1 + 1 + extra, "\(item) grace \(grace): waits \(waits)")
            #expect(host.log.isEmpty, "\(item) grace \(grace): \(host.log)")
            #expect(!b.isHighlighted && !b.hovered, "\(item) grace \(grace): pressed or hover look left")
        }
        host.log = []
        let late = [drag] + empties(6) + [host.mouse(.leftMouseUp, host.centre(item))]
        let waits = host.press(item, late)
        #expect(waits == 7 && host.log.isEmpty, "\(item): a release past the grace: waits \(waits), \(host.log)")
    }
}

/// The button reads down again during the grace: the grace starts over, so a release on the 6th wait after the last
/// "down" still gives exactly one action, although 8 empty "up" waits went by in total.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1bButtonDownAgainRestartsTheGrace() {
    let host = GraceHost()
    defer { host.close() }
    for item in items {
        host.log = []
        host.pointer = host.centre(item)
        // Wait 0 is the drag; empty waits 1-3 read up, 4 reads down, 5-9 read up; the release is wait 10. Without
        // the restart the grace from wait 1 would end at wait 6.
        let steps = [host.mouse(.leftMouseDragged, host.centre(item))] + empties(9)
            + [host.mouse(.leftMouseUp, host.centre(item))]
        let waits = host.press(item, steps, down: { $0 == 4 })
        #expect(waits == steps.count && host.log.count == 1, "\(item): waits \(waits), \(host.log)")
        #expect(!host.button(item).isHighlighted)
    }
}

/// The button leaves the window, the window closes, or the button is disabled or hidden during the grace: the press
/// ends at once and the release inside that would have come runs nothing.
@Test(.timeLimit(.minutes(2))) @MainActor func issue1220Fix1bInterruptedDuringTheGraceGivesNoAction() {
    let cases: [(String, (GraceHost, AnnotateButton) -> Void)] = [
        ("detached", { host, _ in host.strip.removeFromSuperview() }),
        ("window closed", { host, _ in host.window.close() }),
        ("disabled", { _, b in b.isEnabled = false }),
        ("hidden", { _, b in b.isHidden = true }),
    ]
    for (label, interrupt) in cases {
        for item in items {
            let host = GraceHost()
            defer { host.close() }
            if label == "window closed" { host.window.orderBack(nil) }
            let b = host.button(item)
            host.pointer = host.centre(item)
            let steps = [host.mouse(.leftMouseDragged, host.centre(item))] + empties(2)
                + [host.mouse(.leftMouseUp, host.centre(item))]
            // Wait 1 reads up and starts the grace; the interruption lands while wait 2 is pending.
            let waits = host.press(item, steps, before: { if $0 == 2 { interrupt(host, b) } })
            #expect(waits == 3, "\(label) \(item): ended on the wait it was interrupted in; waits \(waits)")
            #expect(host.log.isEmpty, "\(label) \(item): \(host.log)")
            #expect(!b.isHighlighted, "\(label) \(item): pressed look left")
            if label != "window closed" { #expect(!b.hovered, "\(label) \(item): hover left") }
        }
    }
}
}
