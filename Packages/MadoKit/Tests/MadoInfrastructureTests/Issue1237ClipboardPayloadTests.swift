import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MadoInfrastructure

// #1237 (EDIT-08, P7-11): what ⌘C puts on the clipboard. The pasteboard refuses one type's data of 2^28 bytes or more
// (measured on a private pasteboard, see the #1237 handoff); these tests pass small limits instead of huge images.

private func flat(_ width: Int, _ height: Int, bits: Int = 8) throws -> CGImage {
    let info = bits == 16 ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        : CGImageAlphaInfo.premultipliedLast.rawValue
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

private func encoded(_ image: CGImage, _ type: UTType) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

/// Type, size and the first pixel (8-bit RGBA) of encoded data.
private func decoded(_ data: Data) throws -> (type: String, width: Int, height: Int, pixel: [UInt8]) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (try #require(CGImageSourceGetType(source) as String?), image.width, image.height, pixel)
}

@Suite struct Issue1237ClipboardPayloadTests {
    @Test func issue1237DefaultLimitIsTheMeasuredPasteboardLimit() {
        #expect(AnnotatedCopyClipboard.pasteboardLimit == 268_435_456)
    }

    /// Under the limit the copy is TIFF, as `writeObjects([NSImage])` wrote before #1237, and reads back the same.
    @Test func issue1237OrdinaryImageIsTIFF() throws {
        let image = try flat(64, 48)
        let payload = try #require(AnnotatedCopyClipboard.payload(for: image))
        #expect(payload.type == .tiff)
        let back = try decoded(payload.data)
        #expect(back.type == UTType.tiff.identifier && back.width == 64 && back.height == 48)
        #expect(back.pixel == (try decoded(try encoded(image, .png))).pixel)
    }

    /// TIFF data of `limit` bytes or more is refused by the pasteboard, so the copy becomes PNG; one byte more of
    /// room and it stays TIFF.
    @Test func issue1237TIFFAtTheLimitBecomesPNG() throws {
        let image = try flat(256, 256)
        let tiff = try encoded(image, .tiff).count, png = try encoded(image, .png).count
        try #require(png < tiff)
        let atLimit = try #require(AnnotatedCopyClipboard.payload(for: image, limit: tiff))
        #expect(atLimit.type == .png && atLimit.data.count < tiff)
        let back = try decoded(atLimit.data)
        #expect(back.type == UTType.png.identifier && back.width == 256 && back.height == 256)
        #expect(back.pixel == (try decoded(try encoded(image, .tiff))).pixel, "the same pixels")
        #expect(AnnotatedCopyClipboard.payload(for: image, limit: tiff + 1)?.type == .tiff)
    }

    /// Neither fits: nothing, so the caller never clears the clipboard. One byte more of room and PNG fits.
    @Test func issue1237NeitherFitsGivesNothing() throws {
        let image = try flat(256, 256)
        let png = try encoded(image, .png).count
        #expect(AnnotatedCopyClipboard.payload(for: image, limit: png) == nil)
        #expect(AnnotatedCopyClipboard.payload(for: image, limit: png + 1)?.type == .png)
    }

    /// A 16-bit image's TIFF is twice the 8-bit size; the limit is checked against its real size.
    @Test func issue1237DeepImageIsMeasuredAtItsOwnDepth() throws {
        let image = try flat(128, 128, bits: 16)
        let tiff = try encoded(image, .tiff).count
        try #require(tiff > 128 * 128 * 4 * 2)
        #expect(AnnotatedCopyClipboard.payload(for: image, limit: 128 * 128 * 4 + 4096)?.type == .png)
        #expect(AnnotatedCopyClipboard.payload(for: image, limit: tiff + 1)?.type == .tiff)
    }

    /// A cancelled copy encodes nothing.
    @Test(.timeLimit(.minutes(2))) func issue1237CancelledEncodeGivesNothing() async throws {
        let image = try flat(64, 48)
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return AnnotatedCopyClipboard.payload(for: image)
        }.value
        #expect(result == nil)
    }

    /// fix1 M2: PNG read through the stoppable provider (a stop that is never set) holds the source's pixels, every one.
    @Test func issue1237StoppablePNGKeepsEveryPixel() throws {
        let image = try noisy(97, 61)
        let tiff = try encoded(image, .tiff).count
        let payload = try #require(AnnotatedCopyClipboard.payload(for: image, limit: tiff, stop: AnnotatedCopyClipboardStop()))
        #expect(payload.type == .png)
        #expect(try pixels(payload.data) == (try pixels(try encoded(image, .tiff))))
    }

    /// fix1 M2: the stoppable reader skips as asked: a crop of it (CoreGraphics skips the rows above it, measured), in
    /// the middle and at the bottom edge, encodes to the same pixels as the same crop of the source.
    @Test func issue1237StoppableReaderSkipsToTheRightRows() throws {
        let image = try noisy(64, 48)
        for rows in [CGRect(x: 0, y: 20, width: 64, height: 10), CGRect(x: 0, y: 40, width: 64, height: 8)] {
            let reader = try #require(AnnotatedCopyClipboard.stoppable(image, stop: AnnotatedCopyClipboardStop()))
            let cropped = try #require(reader.cropping(to: rows)), expected = try #require(image.cropping(to: rows))
            #expect(try pixels(try encoded(cropped, .png)) == (try pixels(try encoded(expected, .png))), "\(rows)")
        }
    }

    /// fix1 M2: a stop set before the encode gives nothing.
    @Test func issue1237StoppedEncodeGivesNothing() throws {
        let stop = AnnotatedCopyClipboardStop()
        stop.set()
        #expect(AnnotatedCopyClipboard.payload(for: try flat(64, 48), stop: stop) == nil)
    }

    /// fix1 M2: encodes started together run one after the other, never overlapping.
    @Test(.timeLimit(.minutes(2))) func issue1237EncoderRunsOneAtATime() async throws {
        let events = Events()
        let encoder = AnnotatedCopyClipboardEncoder { events.record($0) }
        let image = try noisy(600, 400)
        let limit = try encoded(image, .tiff).count
        let results = await withTaskGroup(of: AnnotatedCopyClipboardPayload?.self) { group in
            for _ in 0..<3 { group.addTask { await encoder.payload(for: image, limit: limit) } }
            var all: [AnnotatedCopyClipboardPayload?] = []
            for await result in group { all.append(result) }
            return all
        }
        #expect(results.allSatisfy { $0?.type == .png })
        #expect(events.all == Array(repeating: [.started, .finished(stopped: false)], count: 3).flatMap { $0 })
    }

    /// fix1 M2: cancelling a copy during a real encode stops it and gives nothing; the next encode then runs and
    /// succeeds. No sleep: the test waits on the encoder's own events.
    @Test(.timeLimit(.minutes(2))) func issue1237CancelledRunningEncodeStopsThenTheNextRuns() async throws {
        let events = Events()
        let encoder = AnnotatedCopyClipboardEncoder { events.record($0) }
        let image = try noisy(3000, 2000)
        let limit = 23_000_000
        let running = Task { await encoder.payload(for: image, limit: limit) }
        try await events.wait { $0 == [.started] }
        running.cancel()
        #expect(await running.value == nil)
        #expect(events.all == [.started, .finished(stopped: true)])
        #expect(await encoder.payload(for: image, limit: limit)?.type == .png)
        #expect(events.all == [.started, .finished(stopped: true), .started, .finished(stopped: false)])
    }

    /// fix1 M2: a copy cancelled while it waits for another's encode never starts its own.
    @Test(.timeLimit(.minutes(2))) func issue1237CancelledWaitingEncodeNeverStarts() async throws {
        let events = Events()
        let encoder = AnnotatedCopyClipboardEncoder { events.record($0) }
        let image = try noisy(3000, 2000)
        let limit = 23_000_000
        let first = Task { await encoder.payload(for: image, limit: limit) }
        try await events.wait { $0 == [.started] }
        let waiting = Task { await encoder.payload(for: try! flat(8, 8)) }
        waiting.cancel()
        first.cancel()
        let waited = await waiting.value, ran = await first.value
        #expect(waited == nil && ran == nil)
        #expect(events.all == [.started, .finished(stopped: true), .skipped])
    }
}

/// An opaque image of random pixels: its PNG takes a real encode (3000×2000: about 0.4 s, about 21 MB).
private func noisy(_ width: Int, _ height: Int) throws -> CGImage {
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

/// Every pixel of encoded data, drawn as 8-bit sRGB RGBA.
private func pixels(_ data: Data) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
}

/// The encoder's steps, recorded from its queue.
private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AnnotatedCopyClipboardEncoder.Event] = []
    func record(_ event: AnnotatedCopyClipboardEncoder.Event) { lock.withLock { recorded.append(event) } }
    var all: [AnnotatedCopyClipboardEncoder.Event] { lock.withLock { recorded } }
    /// Waits until `condition` holds: 10 s of wall time, then the test fails instead of spinning on.
    func wait(_ condition: ([AnnotatedCopyClipboardEncoder.Event]) -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(all) {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for the encoder: \(all)")
                throw CancellationError()
            }
            await Task.yield()
        }
    }
}
