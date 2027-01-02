import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
@testable import MadoInfrastructure

// #1237 fix2 (EDIT-08): a cropped copy is read through the stop, a layout we do not know is drawn first, and a
// cancelled waiting copy gives back its image at once. Crop layout measured in the fix2 handoff: a crop's provider holds
// bytesPerRow × (height − 1) plus the last row's own bytes and starts at the crop's first pixel.

/// Opaque random pixels at 8 or 16 bits per component.
private func noise(_ width: Int, _ height: Int, bits: Int = 8) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let base = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let pixel = 4 * bits / 8, alpha = 3 * bits / 8
    for y in 0..<height {
        let row = base + y * context.bytesPerRow
        arc4random_buf(row, width * pixel)
        for x in 0..<width { memset(row + x * pixel + alpha, 0xFF, bits / 8) }
    }
    return try #require(context.makeImage())
}

/// Every pixel drawn as 16-bit sRGB RGBA, so 8-bit and 16-bit images compare exactly.
private func pixels16(_ image: CGImage) throws -> [UInt16] {
    var out = [UInt16](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 16,
        bytesPerRow: image.width * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
}

private func decoded(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func tiffSize(_ image: CGImage) throws -> Int {
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return data.length
}

/// An image over `bytes`, laid out as given; `extra` bytes after the pixels make a provider of another size.
private func image(over bytes: [UInt8], width: Int, height: Int, bitsPerPixel: Int, rowBytes: Int, info: UInt32,
                   space: CGColorSpace) throws -> CGImage {
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: bitsPerPixel,
        bytesPerRow: rowBytes, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent))
}

private let offOrigin = CGRect(x: 37, y: 23, width: 201, height: 117)

/// Tells when the image it was given is released.
private final class Released: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false
    var isSet: Bool { lock.withLock { released } }
    func set() { lock.withLock { released = true } }
    /// Waits until the image is released: 10 s of wall time, then the test fails.
    func wait() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !isSet {
            guard ContinuousClock.now < deadline else {
                Issue.record("the waiting copy's image was never released")
                throw CancellationError()
            }
            await Task.yield()
        }
    }
}

/// A 64×48 image whose pixels tell `released` when they are freed, that is when the last owner lets the image go.
private func tracked(_ released: Released) throws -> CGImage {
    let size = 64 * 48 * 4
    let bytes = try #require(malloc(size))
    memset(bytes, 0xFF, size)
    let made = CGDataProvider(dataInfo: Unmanaged.passRetained(released).toOpaque(), data: bytes, size: size,
                              releaseData: { info, data, _ in
        free(UnsafeMutableRawPointer(mutating: data))
        Unmanaged<Released>.fromOpaque(info!).takeRetainedValue().set()
    })
    let provider = try #require(made)
    return try #require(CGImage(width: 64, height: 48, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

/// A copy of a tracked image; only the task holds the image, so the test itself never keeps it alive.
private func waitingCopy(_ encoder: AnnotatedCopyClipboardEncoder, _ released: Released) throws
    -> Task<AnnotatedCopyClipboardPayload?, Never> {
    let image = try tracked(released)
    return Task { await encoder.payload(for: image) }
}

/// The encoder's steps, recorded from its queue.
private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AnnotatedCopyClipboardEncoder.Event] = []
    func record(_ event: AnnotatedCopyClipboardEncoder.Event) { lock.withLock { recorded.append(event) } }
    var all: [AnnotatedCopyClipboardEncoder.Event] { lock.withLock { recorded } }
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

@Suite struct Issue1237CropAndWaiterTests {
    /// A cropped image (as the flatten returns for a cropped copy) is read through the stop from its own bytes: an
    /// off-origin crop with an odd width, 8 and 16 bit, and a real flatten with a crop.
    @Test func issue1237CroppedImageIsReadThroughTheStop() throws {
        let flattened = try AnnotationFlattener.flatten(try noise(320, 200), orientation: 1, marks: [], crop: offOrigin)
        for (name, crop) in [("8-bit", try noise(320, 200).cropping(to: offOrigin)),
                             ("16-bit", try noise(320, 200, bits: 16).cropping(to: offOrigin)),
                             ("flatten", flattened)] {
            let crop = try #require(crop)
            #expect(AnnotatedCopyClipboard.stoppablePixels(crop)?.source == .direct, "\(name)")
            #expect(AnnotatedCopyClipboard.stoppable(crop, stop: AnnotatedCopyClipboardStop()) != nil, "\(name)")
        }
    }

    /// Regression guard: with TIFF forced out by the limit, every decoded pixel of the PNG equals the crop's.
    @Test func issue1237CroppedPNGKeepsEveryPixel() throws {
        for (name, source) in [("8-bit", try noise(320, 200)), ("16-bit", try noise(320, 200, bits: 16))] {
            for crop in [try #require(source.cropping(to: offOrigin)),
                         try AnnotationFlattener.flatten(source, orientation: 1, marks: [], crop: offOrigin)] {
                let payload = try #require(AnnotatedCopyClipboard.payload(for: crop, limit: try tiffSize(crop),
                                                                          stop: AnnotatedCopyClipboardStop()), "\(name)")
                #expect(payload.type == .png, "\(name)")
                let back = try decoded(payload.data)
                #expect(back.width == 201 && back.height == 117, "\(name)")
                #expect(try pixels16(back) == (try pixels16(crop)), "\(name): every pixel")
            }
        }
    }

    /// Cancelling the copy of a large crop during its PNG encode stops the encode: it returns well before a whole
    /// encode (about 1.6 s for 6000×4000 noise, measured) could have ended.
    @Test(.timeLimit(.minutes(2))) func issue1237CancelledCroppedEncodeStops() async throws {
        let steps = Steps()
        let encoder = AnnotatedCopyClipboardEncoder { steps.record($0) }
        let crop = try #require(try noise(6000, 4000).cropping(to: CGRect(x: 7, y: 5, width: 5991, height: 3990)))
        // TIFF (95.6 MB) cannot fit, the PNG (about 83 MB) can.
        let running = Task { await encoder.payload(for: crop, limit: 90_000_000) }
        try await steps.wait { $0 == [.started] }
        let cancelled = ContinuousClock.now
        running.cancel()
        let result = await running.value
        let took = ContinuousClock.now - cancelled
        #expect(result == nil)
        #expect(steps.all == [.started, .finished(stopped: true)])
        #expect(took < .milliseconds(500), "stopped \(took) after the cancel")
    }

    /// Bytes of any other size are a layout we do not know: the image is drawn into its own bitmap and keeps its
    /// pixels, RGBA and RGB without alpha.
    @Test func issue1237OtherLayoutIsDrawnAndKeepsItsPixels() throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var rgba = [UInt8](repeating: 0, count: 61 * 4 * 37 + 64)
        arc4random_buf(&rgba, rgba.count)
        for i in stride(from: 3, to: 61 * 4 * 37, by: 4) { rgba[i] = 0xFF }
        var rgb = [UInt8](repeating: 0, count: 61 * 3 * 37 + 5)
        arc4random_buf(&rgb, rgb.count)
        let images = [
            ("RGBA, 64 bytes more", try image(over: rgba, width: 61, height: 37, bitsPerPixel: 32, rowBytes: 61 * 4,
                                              info: CGImageAlphaInfo.premultipliedLast.rawValue, space: sRGB)),
            ("RGB, 5 bytes more", try image(over: rgb, width: 61, height: 37, bitsPerPixel: 24, rowBytes: 61 * 3,
                                            info: CGImageAlphaInfo.none.rawValue, space: sRGB)),
        ]
        for (name, image) in images {
            #expect(AnnotatedCopyClipboard.stoppablePixels(image)?.source == .drawn, "\(name)")
            let payload = try #require(AnnotatedCopyClipboard.payload(for: image, limit: try tiffSize(image),
                                                                      stop: AnnotatedCopyClipboardStop()), "\(name)")
            #expect(payload.type == .png, "\(name)")
            #expect(try pixels16(try decoded(payload.data)) == (try pixels16(image)), "\(name): every pixel")
        }
    }

    /// An image CoreGraphics cannot draw into a bitmap of its own colour space (indexed) and whose bytes are another
    /// size has no stoppable reader; it is still copied, encoded as it is.
    @Test func issue1237UndrawableImageIsStillCopied() throws {
        let table: [UInt8] = [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255]
        let space = try #require(CGColorSpace(indexedBaseSpace: CGColorSpace(name: CGColorSpace.sRGB)!, last: 3,
                                              colorTable: table))
        let indices = (0..<(29 * 17 + 3)).map { UInt8($0 % 4) }
        let image = try image(over: indices, width: 29, height: 17, bitsPerPixel: 8, rowBytes: 29,
                              info: CGImageAlphaInfo.none.rawValue, space: space)
        #expect(AnnotatedCopyClipboard.stoppablePixels(image) == nil)
        #expect(AnnotatedCopyClipboard.stoppable(image, stop: AnnotatedCopyClipboardStop()) == nil)
        let payload = try #require(AnnotatedCopyClipboard.payload(for: image, limit: try tiffSize(image),
                                                                  stop: AnnotatedCopyClipboardStop()))
        #expect(payload.type == .png)
        #expect(try pixels16(try decoded(payload.data)) == (try pixels16(image)))
    }

    /// A copy cancelled while another's encode runs gets nil and releases its image at once, not after that encode.
    @Test(.timeLimit(.minutes(2))) func issue1237CancelledWaiterFreesItsImageAtOnce() async throws {
        let steps = Steps()
        let encoder = AnnotatedCopyClipboardEncoder { steps.record($0) }
        let large = try noise(6000, 4000)
        let running = Task { await encoder.payload(for: large, limit: 90_000_000) }
        try await steps.wait { $0 == [.started] }
        let released = Released()
        let waiting = try waitingCopy(encoder, released)
        waiting.cancel()
        let result = await waiting.value
        #expect(result == nil)
        try await released.wait()
        #expect(steps.all == [.started], "released while the other encode still ran")
        running.cancel()
        _ = await running.value
        #expect(steps.all == [.started, .finished(stopped: true), .skipped])
    }
}
