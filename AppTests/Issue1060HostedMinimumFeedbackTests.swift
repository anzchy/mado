import AppKit
import Testing
import MadoMacUI

/// Runs inside the actual Mado.app host so String(localized:) reads that launch's compiled catalog.
@MainActor @Test(.timeLimit(.minutes(2)))
func issue1060HostedMinimumFeedbackUsesCompiledLocaleAndVisibleText() throws {
    #expect(Bundle.main.bundleIdentifier == "io.github.anzchy.mado")
    let active = String(localized: "Saved as %@")
    if let requested = ProcessInfo.processInfo.environment["MADO_EXPECT_LOCALE"] {
        #expect(Locale.preferredLanguages.first?.hasPrefix(requested) == true)
        #expect(active == (requested == "zh-Hans" ? "已存储为 %@" : "Saved as %@"),
                "the real App host must be running in its requested compiled language")
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    ChromeTitlebarPolicy.apply(to: window, visible: true, fullScreen: false)
    #expect(window.contentMinSize == NSSize(width: 238, height: 168))
    let content = try #require(window.contentView)
    let shortName = "smoke-jpeg-half.jpg"
    let short = AnnotateSaveConfirmationView(fileName: shortName)
    short.messageField.lineBreakMode = .byTruncatingMiddle
    short.messageField.cell?.truncatesLastVisibleLine = true
    content.addSubview(short)
    defer { short.removeFromSuperview() }
    short.fitViewer(to: content.bounds.width)
    let full = String(format: active, shortName)
    #expect(short.messageField.stringValue == full)
    let font = try #require(short.messageField.font)
    let fullWidth = (full as NSString).size(withAttributes: [.font: font]).width * 1.005
    let normalDrawing = try #require(short.messageField.cell).drawingRect(forBounds: short.messageField.bounds)
    #expect(fullWidth <= normalDrawing.width, "short name must render fully at 960 points")
    #expect(abs(short.frame.midX - (content.bounds.width - 64) / 2) <= 1)
    #expect(short.frame.height == 36)
    let fixed = short.frame.width - short.messageField.frame.width
    #expect(window.contentMinSize.width < fixed + 64)

    for width in [960, 640, Int(window.contentMinSize.width), 320, 384, 960] {
        window.setContentSize(NSSize(width: CGFloat(width), height: 640))
        let bounds = content.bounds
        #expect(bounds.width == CGFloat(width))
        for item in [short, short.tick, short.messageField, short.revealButton, short.closeButton] {
            let rect = content.convert(item.bounds, from: item)
            #expect(rect.minX >= 0 && rect.maxX <= bounds.width,
                    "locale=\(Locale.preferredLanguages.first ?? "unknown") width=\(width) item=\(type(of: item)) rect=\(rect)")
            #expect(rect.minY >= 0 && rect.maxY <= bounds.height)
        }
        #expect(short.messageField.frame.width > 0)
        #expect(short.revealButton.isEnabled && short.closeButton.isEnabled)
        if width == Int(window.contentMinSize.width) {
            #expect(short.frame.height > 36, "minimum must use the compact two-row placement")
            let drawing = try #require(short.messageField.cell).drawingRect(forBounds: short.messageField.bounds)
            #expect(fullWidth <= drawing.width,
                    "the short filename should stay fully visible at the true minimum")
        }
    }
}
