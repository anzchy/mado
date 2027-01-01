import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoMacUI
import MadoInfrastructure

// #1237 (EDIT-08, P7-11): copying a very large annotated image. The pasteboard refuses one type's data of 2^28 bytes or
// more (measured on a private pasteboard, see the #1237 handoff); these tests lower `annotateClipboardLimit` instead of
// building a 12000×9000 image. Every test uses the context's own named pasteboard, never `.general`.

/// The copy's encode, held until the test lets it go.
@MainActor final class Issue1237Encode {
    private(set) var calls: [(width: Int, height: Int, limit: Int)] = []
    private(set) var cancelled = 0
    private(set) var handled = 0
    private var waiting: [CheckedContinuation<AnnotatedCopyClipboardPayload?, Never>] = []
    var seam: @MainActor (CGImage, Int) async -> AnnotatedCopyClipboardPayload? {
        { [self] image, limit in
            calls.append((image.width, image.height, limit))
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { waiting.append($0) }
            } onCancel: {
                Task { @MainActor in self.cancelled += 1 }
            }
            Task { @MainActor in self.handled += 1 }
            return result
        }
    }
    var pending: Int { waiting.count }
    func finish(_ payload: AnnotatedCopyClipboardPayload?) {
        guard !waiting.isEmpty else { Issue.record("no encode is waiting"); return }
        waiting.removeFirst().resume(returning: payload)
    }
    func finishAll() { while !waiting.isEmpty { finish(nil) } }
}

/// A flat opaque sRGB image; its TIFF is width×height×4 bytes plus a header, its PNG a few hundred bytes.
func issue1237Flat(_ width: Int, _ height: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

/// Width×height and type of encoded image data, read back with ImageIO.
func issue1237Decoded(_ data: Data?) -> (width: Int, height: Int, type: String)? {
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source) as String?,
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (width, height, type)
}

// fix1 M1: the owner's sentence split at its full stop: the alert's title and, for too large or refused, its body.
private let issue1237TitleKey = "Couldn’t copy the image."
private let issue1237BodyKey = "It may be too large; try saving it instead."
private let issue1237Texts: [(language: String, title: String, body: String)] = [
    ("en", "Couldn’t copy the image.", "It may be too large; try saving it instead."),
    ("zh-Hans", "未能拷贝图片。", "图片可能太大，可以改用存储。"),
]

/// Records which alert the window asked for: the copy's or the save's.
@MainActor final class Issue1237UI: AnnotateNativeUI {
    var copyFailures: [AnnotatedCopyError] = []
    var saveFailures: [AnnotatedCopyError] = []
    func askToLeave(_ prompt: EditDeparturePrompt, window: NSWindow?, answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        answer(.discard)
    }
    func chooseSaveLocation(folder: URL, name: String, type: UTType, window: NSWindow?) async -> URL? { nil }
    func showSaved(_ url: URL, window: NSWindow?) {}
    func showSaveFailure(_ error: AnnotatedCopyError, window: NSWindow?) { saveFailures.append(error) }
    func showCopyFailure(_ error: AnnotatedCopyError, window: NSWindow?) { copyFailures.append(error) }
    func regrantFolder(_ folder: URL, purpose: FolderRegrantPurpose, window: NSWindow?) async -> URL? { nil }
}

/// fix1 M2: the encoder's steps, recorded from its queue.
final class Issue1237Events: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AnnotatedCopyClipboardEncoder.Event] = []
    func record(_ event: AnnotatedCopyClipboardEncoder.Event) { lock.withLock { recorded.append(event) } }
    var all: [AnnotatedCopyClipboardEncoder.Event] { lock.withLock { recorded } }
}

/// An opaque image of random pixels: its PNG is about as large as its pixels and takes a real encode (3000×2000:
/// about 0.4 s and 21 MB, measured).
func issue1237Noisy(_ width: Int, _ height: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let base = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        let row = base + y * context.bytesPerRow
        arc4random_buf(row, width * 4)
        for x in 0..<width { row[x * 4 + 3] = 255 }
    }
    return try #require(context.makeImage())
}

/// fix1 M3: the formats the flattener produces (premultiplied last; 8 or 16 bits or float; the original's RGB space).
func issue1237Formats() throws -> [(name: String, image: CGImage)] {
    func make(_ bits: Int, float: Bool, _ space: CFString, alpha: Bool) throws -> CGImage {
        var info = CGImageAlphaInfo.premultipliedLast.rawValue
        if float { info |= CGBitmapInfo.floatComponents.rawValue }
        let colorSpace = try #require(CGColorSpace(name: space))
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: float ? 32 : bits,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: info))
        for x in 0..<64 {
            context.setFillColor(try #require(CGColor(colorSpace: colorSpace, components: [CGFloat(x) / 63, 0.4, 1 - CGFloat(x) / 63, 1])))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 48))
        }
        if alpha {
            context.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5))
            context.fill(CGRect(x: 20, y: 0, width: 16, height: 16))
        }
        return try #require(context.makeImage())
    }
    return [("8-bit sRGB opaque", try make(8, float: false, CGColorSpace.sRGB, alpha: false)),
            ("8-bit sRGB alpha", try make(8, float: false, CGColorSpace.sRGB, alpha: true)),
            ("8-bit Display P3", try make(8, float: false, CGColorSpace.displayP3, alpha: false)),
            ("16-bit Display P3", try make(16, float: false, CGColorSpace.displayP3, alpha: false)),
            ("16-bit sRGB alpha", try make(16, float: false, CGColorSpace.sRGB, alpha: true)),
            ("float extended linear sRGB", try make(32, float: true, CGColorSpace.extendedLinearSRGB, alpha: false))]
}

@MainActor @Suite(.serialized) struct Issue1237LargeCopyTests {

    /// An ordinary copy, through 拷贝 with the real render, encode and write: the clipboard holds the same types in the
    /// same order as before #1237 (`writeObjects([NSImage])`: TIFF and its legacy name), and the image reads back.
    @Test(.timeLimit(.minutes(3))) func issue1237OrdinaryCopyKeepsTodaysTypesAndOrder() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.enterAnnotateMode()
        context.pasteboard.clearContents()
        context.pasteboard.setString("before", forType: .string)
        try context.strip().button(.copy).performClick(nil)
        try await issue1221Bounded("the copy wrote the clipboard") { context.pasteboard.types?.contains(.tiff) == true }
        #expect(context.pasteboard.types?.map(\.rawValue) == ["public.tiff", "NeXT TIFF v4.0 pasteboard type"])
        let decoded = try #require(issue1237Decoded(context.pasteboard.data(forType: .tiff)))
        #expect(decoded.width == 400 && decoded.height == 600 && decoded.type == UTType.tiff.identifier)
        #expect(context.pasteboard.string(forType: .string) == nil, "the old content was replaced")
    }

    /// A copy whose TIFF would reach the limit goes on the clipboard as PNG alone (other apps still read TIFF: the
    /// system converts it for them), through 拷贝, ⌘C and Edit › Copy, with ✓ after the write.
    @Test(.timeLimit(.minutes(3))) func issue1237LargeCopyIsWrittenAsPNG() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.controller.annotateCopyEncode = nil
        w.controller.annotateClipboardLimit = 65_536
        let entries: [(String, () throws -> Void)] = [("button", w.clickCopy), ("⌘C", w.commandC), ("Edit › Copy", w.editCopy)]
        for (index, (name, entry)) in entries.enumerated() {
            w.context.pasteboard.clearContents()
            w.context.pasteboard.setString("before", forType: .string)
            w.clock.advance(2)
            try entry()
            try await w.waitForRender(index + 1)
            try await w.finish(.success(try issue1237Flat(256, 256)))
            try await issue1221Bounded("\(name): written") { w.writes == index + 1 }
            #expect(w.ui.failures.isEmpty, "\(name): no alert")
            #expect(w.context.pasteboard.types?.first == .png, "\(name): \(String(describing: w.context.pasteboard.types))")
            let decoded = try #require(issue1237Decoded(w.context.pasteboard.data(forType: .png)), "\(name): PNG data")
            #expect(decoded.width == 256 && decoded.height == 256 && decoded.type == UTType.png.identifier)
            #expect(w.clipboardHasImage && w.clipboardMarker == nil, "\(name): the image replaced the old content")
            #expect(w.hud?.kind == .copied, "\(name): ✓ after the write")
        }
    }

    /// A copy that fits neither as TIFF nor as PNG: the clipboard is never cleared (the old content stays), no ✓, and
    /// the existing alert says 「未能拷贝图片。图片可能太大，可以改用存储。」, never the text about a file.
    @Test(.timeLimit(.minutes(3))) func issue1237TooLargeKeepsTheOldClipboardAndSaysSo() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.controller.annotateCopyEncode = nil
        w.controller.annotateClipboardLimit = 64
        try w.clickCopy()
        try await w.waitForRender()
        try await w.finish(.success(try issue1237Flat(256, 256)))
        try await issue1221Bounded("the failure alert") { w.ui.failures.count == 1 }
        #expect(w.ui.failures == [.clipboardRefused])
        #expect(w.writes == 0, "the clipboard was not cleared")
        #expect(w.clipboardMarker == "before" && !w.clipboardHasImage, "the old content stays")
        #expect(w.hud == nil && w.announcements.isEmpty && !w.busy)
        #expect(AlertAnnotateUI.reason(.clipboardRefused) == String(localized: String.LocalizationValue(issue1237BodyKey)))
        #expect(AlertAnnotateUI.reason(.clipboardRefused) != String(localized: "The file couldn't be written."))
    }

    /// A pasteboard that refuses the write, and a render that fails to encode, give the same text; access and a missing
    /// original keep their own reasons (C7 of #1221).
    @Test(.timeLimit(.minutes(3))) func issue1237RefusedWriteAndEncodeFailureGiveTheCopyText() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.writeSucceeds = false
        try w.editCopy()
        try await w.waitForRender()
        try await w.succeed()
        try await issue1221Bounded("refused write alert") { w.ui.failures.count == 1 }
        #expect(w.ui.failures.last == .clipboardRefused)
        #expect(w.hud == nil && !w.busy)
        w.writeSucceeds = true
        for (index, error) in [AnnotatedCopyError.encodeFailed, .writeFailed, .nameExhausted].enumerated() {
            try w.commandC()
            try await w.waitForRender(index + 2)
            try await w.finish(.failure(error))
            try await issue1221Bounded("\(error) alert") { w.ui.failures.count == index + 2 }
            #expect(w.ui.failures.last == .clipboardRefused, "\(error): the copy's own text")
        }
        #expect(w.clipboardMarker == "before", "a render failure leaves the clipboard alone")
    }

    /// fix1 M1: a failed copy has its own alert: title 「未能拷贝图片。」, body 「图片可能太大，可以改用存储。」 for too large
    /// or refused, the other reasons under the same title; a save failure keeps its own title. Exact in both
    /// languages, one catalog entry each, both fit, and the title comes before the body (VoiceOver's order).
    @Test(.timeLimit(.minutes(3))) func issue1237CopyAlertHasItsOwnTitleAndBody() async throws {
        let refused = AlertAnnotateUI.copyFailureAlert(.clipboardRefused)
        #expect(refused.messageText == String(localized: String.LocalizationValue(issue1237TitleKey)))
        #expect(refused.informativeText == String(localized: String.LocalizationValue(issue1237BodyKey)))
        #expect(refused.alertStyle == .warning)
        for error in [AnnotatedCopyError.accessLost, .sourceMissing] {
            let other = AlertAnnotateUI.copyFailureAlert(error)
            #expect(other.messageText == refused.messageText, "\(error): the copy's title")
            #expect(other.informativeText == AlertAnnotateUI.reason(error), "\(error): its own body")
        }
        #expect(String(localized: "The annotated copy wasn't saved.") != refused.messageText, "a save keeps its title")
        for (language, title, body) in issue1237Texts {
            #expect(try issue690CatalogValue(issue1237TitleKey, language) == title, "\(language) title")
            #expect(try issue690CatalogValue(issue1237BodyKey, language) == body, "\(language) body")
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = body
            alert.layout()
            let fields = issue1221Views(NSTextField.self, in: alert.window.contentView)
            let titleField = try #require(fields.first { $0.stringValue == title }, "\(language): the title field")
            let bodyField = try #require(fields.first { $0.stringValue == body }, "\(language): the body field")
            for (text, field) in [(title, titleField), (body, bodyField)] {
                let font = try #require(field.font)
                expectLayoutFits(layoutLabelMeasure(text, font: font, frame: field.frame.size), view: field, shown: text,
                                 locale: language, test: "issue1237CopyAlertHasItsOwnTitleAndBody")
            }
            let top = { (field: NSTextField) in field.convert(field.bounds, to: nil).maxY }
            #expect(top(titleField) > top(bodyField), "\(language): the title is read first")
        }
    }

    /// fix1 M1: the window asks for the copy's alert, not the save's, for every copy failure.
    @Test(.timeLimit(.minutes(3))) func issue1237WindowShowsTheCopyAlert() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        let ui = Issue1237UI()
        w.controller.annotateUI = ui
        w.writeSucceeds = false
        try w.clickCopy()
        try await w.waitForRender()
        try await w.succeed()
        try await issue1221Bounded("copy alert") { ui.copyFailures.count == 1 }
        try w.commandC()
        try await w.waitForRender(2)
        try await w.finish(.failure(.accessLost))
        try await issue1221Bounded("second copy alert") { ui.copyFailures.count == 2 }
        #expect(ui.copyFailures == [.clipboardRefused, .accessLost] && ui.saveFailures.isEmpty)
    }

    /// fix1 M3: an ordinary copy writes exactly what `writeObjects([NSImage])` wrote before #1237, for every format
    /// the flattener makes: the same types in the same order and the same TIFF bytes (profile, alpha, depth, no DPI
    /// tag, pixels).
    @Test(.timeLimit(.minutes(3))) func issue1237OrdinaryCopyEqualsTheOldWrite() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        w.controller.annotateCopyEncode = nil
        w.controller.annotateClipboardWrite = { pasteboard, objects in
            pasteboard.clearContents()
            return pasteboard.writeObjects(objects)
        }
        let old = NSPasteboard(name: NSPasteboard.Name("mado.issue1237.old.\(UUID().uuidString)"))
        defer { old.releaseGlobally() }
        for (index, format) in try issue1237Formats().enumerated() {
            old.clearContents()
            #expect(old.writeObjects([NSImage(cgImage: format.image, size: NSSize(width: format.image.width, height: format.image.height))]))
            w.clock.advance(2)
            try w.clickCopy()
            try await w.waitForRender(index + 1)
            try await w.finish(.success(format.image))
            try await issue1221Bounded("\(format.name): written") { w.context.pasteboard.data(forType: .tiff) != nil && !w.busy }
            #expect(w.context.pasteboard.types == old.types, "\(format.name): types and order")
            #expect(w.context.pasteboard.data(forType: .tiff) == old.data(forType: .tiff), "\(format.name): the same TIFF")
            #expect(NSImage(pasteboard: w.context.pasteboard)?.size == NSSize(width: 64, height: 48), "\(format.name): points")
            w.context.pasteboard.clearContents()
        }
    }

    /// fix1 M3: a 144 DPI original, copied through the real render: the copy is the pixel size in points with no DPI
    /// tag, as the old write gave (it made the NSImage's size the pixel size).
    @Test(.timeLimit(.minutes(3))) func issue1237HighDPISourceCopiesAtItsPixelSize() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try issue1237Flat(400, 600),
                                   [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        try (data as Data).write(to: context.first)
        let controller = try await context.open()
        controller.enterAnnotateMode()
        try context.strip().button(.copy).performClick(nil)
        try await issue1221Bounded("the copy wrote the clipboard") { context.pasteboard.data(forType: .tiff) != nil }
        let tiff = try #require(context.pasteboard.data(forType: .tiff))
        let source = try #require(CGImageSourceCreateWithData(tiff as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 400 && props[kCGImagePropertyPixelHeight] as? Int == 600)
        #expect(props[kCGImagePropertyDPIWidth] == nil && props[kCGImagePropertyDPIHeight] == nil, "no DPI tag, as before")
        #expect(NSImage(pasteboard: context.pasteboard)?.size == NSSize(width: 400, height: 600))
    }

    /// fix1 M2: cancelling a copy during a real encode stops that encode early; the next copy's encode starts only
    /// after it ended, and that copy is written.
    @Test(.timeLimit(.minutes(3))) func issue1237CancelDuringARealEncodeThenCopyAgain() async throws {
        let w = try await Issue1221Window()
        defer { w.close() }
        let events = Issue1237Events()
        w.controller.annotateCopyEncode = nil
        w.controller.annotateClipboardEncoder = AnnotatedCopyClipboardEncoder { events.record($0) }
        // TIFF (24 MB) does not fit, PNG (about 21 MB) does: the slow encode.
        w.controller.annotateClipboardLimit = 23_000_000
        let image = try issue1237Noisy(3000, 2000)
        try w.clickCopy()
        try await w.waitForRender()
        try await w.finish(.success(image))
        try await issue1221Bounded("encode started") { events.all == [.started] }
        w.controller.leaveAnnotateMode(.changeImage, proceed: {})
        try await issue1221Bounded("encode stopped") { events.all.count == 2 }
        #expect(events.all == [.started, .finished(stopped: true)], "\(events.all)")
        w.controller.enterAnnotateMode()
        try w.clickCopy()
        try await w.waitForRender(2)
        try await w.finish(.success(image))
        try await issue1221Bounded("second copy written") { w.writes == 1 && !w.busy }
        #expect(events.all == [.started, .finished(stopped: true), .started, .finished(stopped: false)])
        #expect(w.context.pasteboard.types?.first == .png && w.hud != nil && w.ui.failures.isEmpty)
    }

    /// The encode runs after the render; a result that arrives after the copy ended — the image changed, the window
    /// closed, Annotate Mode was left (what 完成 does) or left and entered again for a newer copy — changes nothing and
    /// its encode is cancelled. 完成 itself is dropped while the copy runs, so that copy ends normally.
    @Test(.timeLimit(.minutes(3))) func issue1237LateEncodeResultChangesNothing() async throws {
        for reason in ["change image", "close", "leave", "newer copy", "done clicked"] {
            let w = try await Issue1221Window()
            defer { w.close() }
            let encode = Issue1237Encode()
            w.controller.annotateCopyEncode = encode.seam
            try w.clickCopy()
            try await w.waitForRender()
            try await w.succeed()
            try await issue1221Bounded("\(reason): encode reached") { encode.pending == 1 }
            #expect(w.busy, "\(reason): still copying while it encodes")
            let late = AnnotatedCopyClipboardPayload(type: .png, data: try #require(issue1237PNG(try issue1237Flat(8, 8))))
            switch reason {
            case "change image":
                w.controller.leaveAnnotateMode(.changeImage, proceed: {})
            case "close":
                let window = try #require(w.controller.window)
                #expect(w.controller.windowShouldClose(window))
                window.close()
            case "leave":
                w.controller.leaveAnnotateMode(.escape, proceed: {})
            case "newer copy":
                w.controller.leaveAnnotateMode(.changeImage, proceed: {})
                w.controller.enterAnnotateMode()
                try w.clickCopy()
                try await w.waitForRender(2)
                try await w.succeed()
                try await issue1221Bounded("newer encode reached") { encode.pending == 2 }
            default:
                try w.strip.button(.done).performClick(nil)
                #expect(w.controller.session.isAnnotating && w.busy, "完成 is dropped while copying")
            }
            let before = encode.handled
            encode.finish(late)
            try await issue1221Bounded("\(reason): late result handled") { encode.handled > before }
            if reason == "done clicked" {
                #expect(w.writes == 1 && w.context.pasteboard.types?.first == .png && w.hud != nil, "the copy ended normally")
                continue
            }
            try await issue1221Bounded("\(reason): the encode was cancelled") { encode.cancelled >= 1 }
            #expect(w.writes == 0 && w.clipboardMarker == "before", "\(reason): the late result never touches the clipboard")
            #expect(w.hud == nil && w.ui.failures.isEmpty && w.announcements.isEmpty, "\(reason): no ✓, no alert")
            if reason == "newer copy" {
                #expect(w.busy, "the old result did not end the newer copy")
                let newer = AnnotatedCopyClipboardPayload(type: .tiff, data: try #require(issue1237TIFF(try issue1237Flat(8, 8))))
                encode.finish(newer)
                try await issue1221Bounded("newer copy written") { w.writes == 1 }
                #expect(w.context.pasteboard.types?.first == .tiff && w.hud != nil && !w.busy)
            }
        }
    }
}

func issue1237PNG(_ image: CGImage) -> Data? { issue1237Encode(image, .png) }
func issue1237TIFF(_ image: CGImage) -> Data? { issue1237Encode(image, .tiff) }
private func issue1237Encode(_ image: CGImage, _ type: UTType) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}
