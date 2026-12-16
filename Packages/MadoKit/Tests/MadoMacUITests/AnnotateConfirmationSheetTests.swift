import AppKit
import Testing
import MadoCore
import MadoApplication
@testable import MadoMacUI

// #690 (P7-11) WI-5: page 39 `?saved=1` (B9) and `?sheet=unsaved` (B10).

@MainActor private final class SheetContainer: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private func container(_ size: CGSize = CGSize(width: 1280, height: 800)) -> (SheetContainer, NSWindow) {
    _ = NSApplication.shared
    let container = SheetContainer(frame: NSRect(origin: .zero, size: size))
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = container
    container.appearance = NSAppearance(named: .aqua)
    return (container, window)
}

@MainActor private func frameInContainer(_ view: NSView) throws -> CGRect {
    let superview = try #require(view.superview), content = try #require(view.window?.contentView)
    return superview.convert(view.frame, to: content)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue690ConfirmationFrame() {
    let (host, window) = container()
    defer { window.close() }
    let confirmation = AnnotateSaveConfirmationView(fileName: "DSC_0342-annotated.jpg")
    host.addSubview(confirmation)
    host.layoutSubtreeIfNeeded()
    let frame = confirmation.frame
    #expect(frame.height == 36 && frame.minY == 12, "\(frame)")
    #expect(abs(frame.midX - 608) <= 1, "centred on the image area, not the window: \(frame)")
    #expect(frame.width > 200 && frame.width < 480, "\(frame)")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue690ConfirmationFollowsWidth() {
    let (host, window) = container(CGSize(width: 1440, height: 900))
    defer { window.close() }
    let confirmation = AnnotateSaveConfirmationView(fileName: "DSC_0342-annotated.jpg")
    host.addSubview(confirmation)
    host.layoutSubtreeIfNeeded()
    #expect(abs(confirmation.frame.midX - 688) <= 1 && confirmation.frame.minY == 12)
    host.setFrameSize(NSSize(width: 1280, height: 800))
    #expect(abs(confirmation.frame.midX - 608) <= 1 && confirmation.frame.minY == 12)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue690ConfirmationContent() throws {
    let (host, window) = container()
    defer { window.close() }
    let confirmation = AnnotateSaveConfirmationView(fileName: "DSC_0342-annotated.jpg")
    host.addSubview(confirmation)
    host.layoutSubtreeIfNeeded()
    #expect(confirmation.messageField.stringValue == "Saved as DSC_0342-annotated.jpg")
    #expect(confirmation.revealButton.title == "Show in Finder")
    #expect(confirmation.closeButton.accessibilityLabel() == "Close")
    #expect(confirmation.accessibilityIdentifier() == "annotate.saved")
    let tick = try #require(AnnotatePaint.confirmationTick.usingColorSpace(.sRGB))
    #expect([tick.redComponent, tick.greenComponent, tick.blueComponent].map { Int(($0 * 255).rounded()) } == [22, 163, 74])
    #expect(confirmation.tick.contentTintColor == AnnotatePaint.confirmationTick)
    // Every piece sits inside the 36-point bar: padding 6 6 6 12, a 24-point button.
    #expect(confirmation.revealButton.frame.height == 24 && confirmation.closeButton.frame.size == CGSize(width: 24, height: 24))
    #expect(confirmation.closeButton.frame.maxX == confirmation.bounds.width - 6)
    #expect(confirmation.tick.frame.minX == 12)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue690ConfirmationButtonsReport() {
    let (host, window) = container()
    defer { window.close() }
    let confirmation = AnnotateSaveConfirmationView(fileName: "a-annotated.png")
    host.addSubview(confirmation)
    var log: [String] = []
    confirmation.onReveal = { log.append("reveal") }
    confirmation.onClose = { log.append("close") }
    confirmation.revealButton.performClick(nil)
    confirmation.closeButton.performClick(nil)
    #expect(log == ["reveal", "close"])
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1060ViewerConfirmationCompactsAndRestores() throws {
    let (host, window) = container(CGSize(width: 960, height: 640))
    defer { window.close() }
    let filename = "pre" + String(repeating: "a", count: 80) + "end.png"
    let confirmation = AnnotateSaveConfirmationView(fileName: filename)
    confirmation.messageField.lineBreakMode = .byTruncatingMiddle
    host.addSubview(confirmation)
    confirmation.fitViewer(to: host.bounds.width)
    let normal = confirmation.frame
    #expect(normal.height == 36)
    #expect(abs(normal.midX - (960 - 64) / 2) <= 1)
    #expect(confirmation.revealButton.frame.minX == confirmation.messageField.frame.maxX + 10)
    host.setFrameSize(NSSize(width: 238, height: 168))
    let compact = confirmation.frame
    #expect(compact.minX >= 0 && compact.maxX <= host.bounds.width)
    #expect(compact.midX == host.bounds.midX)
    #expect(compact.height == 62)
    #expect(confirmation.messageField.frame.width > 0)
    #expect(confirmation.bounds.contains(confirmation.revealButton.frame))
    #expect(confirmation.bounds.contains(confirmation.closeButton.frame))
    #expect(confirmation.revealButton.frame.minY == 32)
    #expect(confirmation.closeButton.frame.minY == 32)
    let font = try #require(confirmation.messageField.font)
    let preview = "Saved as pre…end.png"
    let textWidth = (preview as NSString).size(withAttributes: [.font: font]).width * 1.005
    let drawing = try #require(confirmation.messageField.cell).drawingRect(forBounds: confirmation.messageField.bounds)
    #expect(textWidth <= drawing.width)
    host.setFrameSize(NSSize(width: 960, height: 640))
    #expect(confirmation.frame == normal)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1060ViewerConfirmationShortAndExtensionlessFit() throws {
    let (host, window) = container(CGSize(width: 238, height: 168))
    defer { window.close() }
    for filename in ["abc", "longnamestem", "a.png"] {
        let confirmation = AnnotateSaveConfirmationView(fileName: filename)
        host.addSubview(confirmation)
        confirmation.fitViewer(to: host.bounds.width)
        #expect(confirmation.frame.minX >= 0 && confirmation.frame.maxX <= host.bounds.width)
        #expect(confirmation.messageField.frame.width > 0)
        #expect(confirmation.bounds.contains(confirmation.revealButton.frame))
        #expect(confirmation.bounds.contains(confirmation.closeButton.frame))
        confirmation.removeFromSuperview()
    }
    let withoutFont = AnnotateSaveConfirmationView(fileName: "fallback-font.png")
    host.addSubview(withoutFont)
    withoutFont.messageField.font = nil
    #expect(withoutFont.messageField.font == nil)
    withoutFont.fitViewer(to: host.bounds.width)
    #expect(withoutFont.frame.minX >= 0 && withoutFont.frame.maxX <= host.bounds.width)
}
