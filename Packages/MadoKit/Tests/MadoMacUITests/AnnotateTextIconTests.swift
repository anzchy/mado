import AppKit
import Testing
@testable import MadoMacUI

/// Page 39, annotate.html: the text tool is the same drawn T in either system language.
@MainActor private func iconPixels(_ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 72,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: 72, height: 72).fill()
    context.cgContext.scaleBy(x: 4, y: 4)
    draw()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

@MainActor private func page39T() -> NSBitmapImageRep {
    iconPixels {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 5, y: 17))
        path.line(to: CGPoint(x: 5, y: 19))
        path.line(to: CGPoint(x: 19, y: 19))
        path.line(to: CGPoint(x: 19, y: 17))
        path.move(to: CGPoint(x: 12, y: 19))
        path.line(to: CGPoint(x: 12, y: 5))
        path.move(to: CGPoint(x: 9, y: 5))
        path.line(to: CGPoint(x: 15, y: 5))
        let transform = AffineTransform(scaleByX: 18.0 / 24, byY: 18.0 / 24)
        path.transform(using: transform)
        path.lineWidth = 1.6 * 18.0 / 24
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.black.setStroke()
        path.stroke()
    }
}

@MainActor private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Int {
    var channels = [Int](repeating: 0, count: 4)
    rep.getPixel(&channels, atX: x, y: y)
    return channels[3]
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1244TextButtonRendersPage39TInBothAppearances() throws {
    _ = NSApplication.shared
    let expected = page39T()
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let strip = AnnotateStripView(frame: .zero)
        strip.appearance = NSAppearance(named: appearance)
        let button = strip.button(.text)
        let image = try #require(button.image)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(image.isTemplate)
        let actual = iconPixels {
            image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18), from: .zero,
                       operation: .sourceOver, fraction: 1)
        }
        var mismatches = 0
        for y in 0..<72 {
            for x in 0..<72 where abs(alpha(actual, x, y) - alpha(expected, x, y)) > 64 {
                mismatches += 1
            }
        }
        #expect(mismatches < 24, "\(appearance): T ink differs in \(mismatches) pixels")
        #expect(button.frame == NSRect(x: 8, y: 117, width: 32, height: 32))
        let name = AnnotateStripView.name(.text)
        #expect(button.accessibilityLabel() == name)
        #expect(button.toolTip == "\(name) T")
        #expect(button.state == .off && !((button as! AnnotateButton).filled))
        strip.update(AnnotateStripState(tool: .text, canUndo: false, canRedo: false,
                                        canSave: false, canCopy: false))
        #expect(button.state == .on && (button as! AnnotateButton).filled)
        #expect(button.image === image)
    }
}
