import AppKit
import Testing
import MadoApplication

@MainActor private func thumbnailIconInkSize987(_ image: NSImage, canvas: NSSize) throws -> NSSize {
    let scale = 2
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: Int(ceil(canvas.width)) * scale,
                                            pixelsHigh: Int(ceil(canvas.height)) * scale,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0))
    let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    image.draw(in: NSRect(x: (canvas.width - image.size.width) / 2,
                          y: (canvas.height - image.size.height) / 2,
                          width: image.size.width, height: image.size.height))
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
            minX = min(minX, x); minY = min(minY, y)
            maxX = max(maxX, x); maxY = max(maxY, y)
        }
    }
    #expect(maxX >= minX && maxY >= minY, "the icon has visible ink")
    return NSSize(width: CGFloat(maxX - minX + 1) / CGFloat(scale),
                  height: CGFloat(maxY - minY + 1) / CGFloat(scale))
}

@MainActor func expectThumbnailIconAt16Points987(_ button: NSButton, symbol: String) throws {
    let image = try #require(button.image)
    let reference = try #require(NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .regular)))
    let actualInk = try thumbnailIconInkSize987(image, canvas: image.size)
    let expectedInk = try thumbnailIconInkSize987(reference, canvas: image.size)
    #expect(abs(actualInk.width - expectedInk.width) <= 0.5, "\(symbol) glyph width matches the 16 pt symbol")
    #expect(abs(actualInk.height - expectedInk.height) <= 0.5, "\(symbol) glyph height matches the 16 pt symbol")
}

private let issue987Translations: [String: [String: String]] = [
    "en": ["Save": "Save", "Copy": "Copy", "Annotate": "Annotate",
           "Open in Mado": "Open in Mado", "Recognise Table": "Recognise Table", "Move to Trash": "Move to Trash"],
    "zh-Hans": ["Save": "存储", "Copy": "拷贝", "Annotate": "标注",
                "Open in Mado": "在 Mado 中打开", "Recognise Table": "识别表格", "Move to Trash": "移到废纸篓"]
]

@MainActor private func issue987Views(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { issue987Views($0) }
}

@MainActor private func issue987Render(locale: String, saved: Bool, imageHeight: CGFloat) -> CaptureThumbnailView {
    let view = CaptureThumbnailView(localize: { issue987Translations[locale]?[$0] ?? $0 })
    let actions: [CaptureThumbnailAction] = saved
        ? [.copy, .annotate, .openInMado, .recogniseTable, .moveToTrash]
        : [.save, .copy, .annotate, .openInMado, .recogniseTable]
    let area = CaptureThumbnailLayout.areaHeight(imageHeight: imageHeight, actionCount: actions.count)
    view.frame = NSRect(x: 0, y: 0, width: 272,
                        height: area + 2 * CaptureThumbnailLayout.border + CaptureThumbnailLayout.gap
                            + CaptureThumbnailLayout.statusHeight + 32)
    view.render(image: nil, imageHeight: area, actions: actions, statusLine: "Fixture", accessibilityName: "Fixture")
    view.setHovered(true)
    return view
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue987EveryThumbnailLabelFitsAndFramesAlign() throws {
    emitLayoutMetricsFingerprint()
    for locale in ["en", "zh-Hans"] {
      for saved in [true, false] {
       for imageHeight in [CaptureThumbnailLayout.minImageHeight, CaptureThumbnailLayout.maxImageHeight] {
        for scale in [CGFloat(1), CGFloat(2)] {
        let view = issue987Render(locale: locale, saved: saved, imageHeight: imageHeight)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: view.bounds.width,
                                                  height: view.bounds.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        let all = issue987Views(view)
        let thumb = try #require(all.first { $0.accessibilityIdentifier() == "capture.thumbnail.thumb" })
        let close = try #require(all.first { $0.accessibilityIdentifier() == "capture.thumbnail.close" })
        let status = try #require(all.first { $0.accessibilityIdentifier() == "capture.thumbnail.status" })
        let buttons = (view.actionButtons)
        #expect(buttons.count == 5)
        for button in buttons {
            let font = try #require(button.font)
            let textWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
            let measured = layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                                               textWidth: textWidth, frame: button.frame.size)
            let row = buttons.filter { abs($0.frame.midY - button.frame.midY) < 0.1 }
            print("issue987 measure locale=\(locale) saved=\(saved) imageHeight=\(imageHeight) scale=\(scale) " +
                  "title=\(button.title) needed=\(measured.required.width) given=\(button.frame.width) " +
                  "cut=\(!measured.fits) rowY=\(button.frame.minY) intrinsicHeight=\(button.intrinsicContentSize.height)")
            expectLayoutFits(measured, view: button, shown: button.title, locale: locale,
                             test: "issue987EveryThumbnailLabelFitsAndFramesAlign")
            #expect(row.allSatisfy { abs($0.frame.minY - button.frame.minY) < 0.01 })
            #expect(row.allSatisfy { abs($0.intrinsicContentSize.height - button.intrinsicContentSize.height) < 0.01 })
            #expect(button.image?.isTemplate == true)
            #expect(!button.frame.intersects(close.frame))
            #expect(thumb.bounds.insetBy(dx: CaptureThumbnailLayout.border, dy: CaptureThumbnailLayout.border)
                .contains(button.frame))
            let inRoot = button.convert(button.bounds, to: view)
            #expect(!inRoot.intersects(status.frame))
            #expect(button.hitTest(NSPoint(x: button.frame.midX, y: button.frame.midY)) === button)
            for x in [button.frame.minX + 1, button.frame.maxX - 1] {
                for y in [button.frame.minY + 1, button.frame.maxY - 1] {
                    #expect(button.hitTest(NSPoint(x: x, y: y)) === button)
                }
            }
            for edge in [button.frame.minX, button.frame.maxX, button.frame.minY, button.frame.maxY] {
                #expect(abs(edge * scale - (edge * scale).rounded()) < 0.001)
            }
        }
        window.contentView = nil
       }
      }
    }
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func issue987NativeThumbnailFixtureScreenshots() throws {
    guard let stage = ProcessInfo.processInfo.environment["MADO_987_SHOT_STAGE"],
          let output = ProcessInfo.processInfo.environment["MADO_987_SHOT_DIR"] else { return }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestAssets/synthetic/landscape-3x2.png")
    let data = try Data(contentsOf: fixture)
    let image = try #require(NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    for locale in ["en", "zh-Hans"] {
     for saved in [true, false] {
        let view = issue987Render(locale: locale, saved: saved, imageHeight: 150)
        let actions: [CaptureThumbnailAction] = saved
            ? [.copy, .annotate, .openInMado, .recogniseTable, .moveToTrash]
            : [.save, .copy, .annotate, .openInMado, .recogniseTable]
        view.render(image: image, imageHeight: 150, actions: actions, statusLine: "Fixture",
                    accessibilityName: "Fixture")
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.setHovered(true)
        view.displayIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let file = directory.appendingPathComponent("\(stage)-\(locale)-\(saved ? "saved" : "unsaved").png")
        try png.write(to: file)
        print("issue987 screenshot \(file.path)")
        window.contentView = nil
     }
    }
}
