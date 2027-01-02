import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// #1237 (EDIT-08): what ⌘C puts on the clipboard: one type and its data, encoded before the clipboard is cleared.
public struct AnnotatedCopyClipboardPayload: Equatable, Sendable {
    public let type: UTType
    public let data: Data
    public init(type: UTType, data: Data) {
        self.type = type
        self.data = data
    }
}

/// #1237 fix1 M2: tells a running clipboard encode to stop; set from any thread.
public final class AnnotatedCopyClipboardStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public var isSet: Bool { lock.withLock { stopped } }
    public func set() { lock.withLock { stopped = true } }
}

/// #1237: encodes an Annotated Copy for the clipboard.
public enum AnnotatedCopyClipboard {
    /// The pasteboard refuses one type's data of this many bytes or more (measured #1237, macOS 26.4).
    public static let pasteboardLimit = 268_435_456

    /// The copy as the clipboard takes it, with every type's data under `limit` bytes. TIFF when it fits, written as
    /// `writeObjects([NSImage])` wrote it before #1237 (same bytes, measured), so ordinary copies paste where they
    /// did; PNG alone when the TIFF would not fit (apps that ask for TIFF still get it: the system converts the PNG
    /// for them); nil when neither fits, or once `stop` is set or the calling task is cancelled. Nothing here touches
    /// a pasteboard, so the caller knows before it clears the old content.
    public static func payload(for image: CGImage, limit: Int = pasteboardLimit,
                               stop: AnnotatedCopyClipboardStop? = nil) -> AnnotatedCopyClipboardPayload? {
        let stopped = { stop?.isSet == true || Task.isCancelled }
        // An uncompressed TIFF is the pixels at the image's own depth plus a header: one that cannot fit is skipped.
        // TIFF writes the pixels out as they are (241 MB in 0.05 s, measured), so it needs no stop of its own.
        let pixels = image.width * image.height * max(image.bitsPerPixel, 8) / 8
        if pixels < limit {
            guard !stopped() else { return nil }
            if let tiff = encode(image, as: .tiff), tiff.count < limit { return AnnotatedCopyClipboardPayload(type: .tiff, data: tiff) }
        }
        guard !stopped() else { return nil }
        let png = encode(stoppable(image, stop: stop) ?? image, as: .png)
        guard !stopped(), let png, png.count < limit else { return nil }
        return AnnotatedCopyClipboardPayload(type: .png, data: png)
    }

    /// The encoded bytes, handed over without copying them again (`NSMutableData as Data` would).
    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let owner = EncodedBytes(data)
        return Data(bytesNoCopy: data.mutableBytes, count: data.length, deallocator: .custom { _, _ in owner.release() })
    }

    /// fix2: where the stoppable reader takes an image's pixels from.
    enum PixelSource: Equatable, Sendable {
        /// The image's own bytes: rows of `bytesPerRow`, the last one possibly without its padding.
        case direct
        /// A bitmap of the same depth and colour space the image was drawn into.
        case drawn
    }

    /// fix2: pixels laid out as `layout` says (size, row bytes, format), and where they came from.
    struct StoppablePixels {
        let bytes: CFData
        let layout: CGImage
        let source: PixelSource
    }

    /// fix2: the image's own bytes when their count is exactly the layout's: `bytesPerRow × height`, or
    /// `bytesPerRow × (height − 1)` plus the last row's own bytes. A crop (`CGImage.cropping(to:)`, which the flatten
    /// returns for a cropped copy) starts at the crop's first pixel and leaves the padding off its last row (measured
    /// for 8-bit, 16-bit and float, off-origin, odd widths, at the edges). Any other count is a layout we do not know,
    /// so the image is drawn into its own bitmap of the same depth and colour space instead. nil when that bitmap
    /// cannot be made (a colour space CoreGraphics cannot draw into, such as indexed): the copy then encodes the image
    /// as it is, which a cancel cannot stop inside the encode.
    static func stoppablePixels(_ image: CGImage) -> StoppablePixels? {
        let rowBytes = image.bytesPerRow, height = image.height
        let lastRow = (image.width * image.bitsPerPixel + 7) / 8
        if let bytes = image.dataProvider?.data,
           [rowBytes * height, rowBytes * (height - 1) + lastRow].contains(CFDataGetLength(bytes)) {
            return StoppablePixels(bytes: bytes, layout: image, source: .direct)
        }
        let float = image.bitmapInfo.contains(.floatComponents)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (float ? CGBitmapInfo.floatComponents.rawValue : 0)
        let depth = float ? 32 : image.bitsPerComponent > 8 ? 16 : 8
        guard let space = image.colorSpace, let context = CGContext(data: nil, width: image.width, height: height,
            bitsPerComponent: depth, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: height))
        guard let drawn = context.makeImage(), let bytes = drawn.dataProvider?.data else { return nil }
        return StoppablePixels(bytes: bytes, layout: drawn, source: .drawn)
    }

    /// fix1 M2: the same pixels, read by the encoder row by row through a provider that hands over nothing once
    /// `stop` is set. ImageIO's PNG encoder then ends within about a millisecond (measured: a 4.1 s 9000×6700 encode
    /// stopped after 0.43 s returned 0.000 s later) — with a truncated file, which the caller discards because `stop`
    /// is set. A refusing output consumer does not help: ImageIO writes the whole file in one call at the end
    /// (measured). nil keeps the image as it is (no stop asked for, or no bitmap could be made, see `stoppablePixels`).
    /// Internal for the tests.
    static func stoppable(_ image: CGImage, stop: AnnotatedCopyClipboardStop?) -> CGImage? {
        guard let stop, let pixels = stoppablePixels(image), let space = pixels.layout.colorSpace else { return nil }
        let layout = pixels.layout
        let reader = StoppableReader(pixels.bytes, total: layout.bytesPerRow * layout.height, stop: stop)
        var callbacks = CGDataProviderSequentialCallbacks(version: 0, getBytes: { info, buffer, count in
            Unmanaged<StoppableReader>.fromOpaque(info!).takeUnretainedValue().read(into: buffer, count: count)
        }, skipForward: { info, count in
            Unmanaged<StoppableReader>.fromOpaque(info!).takeUnretainedValue().skip(count)
        }, rewind: { info in
            Unmanaged<StoppableReader>.fromOpaque(info!).takeUnretainedValue().offset = 0
        }, releaseInfo: { info in
            Unmanaged<StoppableReader>.fromOpaque(info!).release()
        })
        guard let provider = CGDataProvider(sequentialInfo: Unmanaged.passRetained(reader).toOpaque(),
                                            callbacks: &callbacks) else { return nil }
        return CGImage(width: layout.width, height: layout.height, bitsPerComponent: layout.bitsPerComponent,
                       bitsPerPixel: layout.bitsPerPixel, bytesPerRow: layout.bytesPerRow, space: space,
                       bitmapInfo: layout.bitmapInfo, provider: provider, decode: layout.decode,
                       shouldInterpolate: layout.shouldInterpolate, intent: layout.renderingIntent)
    }
}

/// fix1 M2: at most one clipboard encode runs at a time, on its own serial queue (never a cooperative thread). A
/// cancelled copy stops its running encode early and never starts one that is still waiting; fix2: a waiting copy
/// that is cancelled gives back its image and returns at once, without waiting behind the running encode.
public final class AnnotatedCopyClipboardEncoder: Sendable {
    public enum Event: Equatable, Sendable {
        case started
        /// `stopped`: the copy was cancelled while it encoded; its result was discarded.
        case finished(stopped: Bool)
        /// Cancelled while it waited: never encoded.
        case skipped
    }

    /// The App's one encoder, shared by every window.
    public static let shared = AnnotatedCopyClipboardEncoder()

    private let queue = DispatchQueue(label: "io.github.anzchy.mado.annotate.clipboard-encode", qos: .userInitiated)
    private let events: (@Sendable (Event) -> Void)?

    /// `events` is told each step on the encode queue; tests record it.
    public init(events: (@Sendable (Event) -> Void)? = nil) { self.events = events }

    public func payload(for image: CGImage, limit: Int = AnnotatedCopyClipboard.pasteboardLimit) async -> AnnotatedCopyClipboardPayload? {
        let request = EncodeRequest(image)
        let events = events, queue = queue
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.install(continuation)
                // The block holds the request, not the image: a cancel before it runs empties the request.
                queue.async {
                    guard let image = request.start() else {
                        events?(.skipped)
                        return
                    }
                    events?(.started)
                    let payload = AnnotatedCopyClipboard.payload(for: image, limit: limit, stop: request.stop)
                    events?(.finished(stopped: request.stop.isSet))
                    request.finish(request.stop.isSet ? nil : payload)
                }
            }
        } onCancel: {
            request.cancel()
        }
    }
}

/// fix2: one copy's encode: its image until the queue takes it, and the copy waiting for the result. A cancel stops a
/// running encode, and empties a waiting one (the image is released and the copy gets nil now).
private final class EncodeRequest: @unchecked Sendable {
    let stop = AnnotatedCopyClipboardStop()
    private let lock = NSLock()
    private var image: CGImage?
    private var continuation: CheckedContinuation<AnnotatedCopyClipboardPayload?, Never>?
    private var cancelled = false
    private var started = false

    init(_ image: CGImage) { self.image = image }

    /// A request cancelled before its continuation is installed returns at once.
    func install(_ continuation: CheckedContinuation<AnnotatedCopyClipboardPayload?, Never>) {
        let now = lock.withLock { () -> Bool in
            if cancelled { return true }
            self.continuation = continuation
            return false
        }
        if now { continuation.resume(returning: nil) }
    }

    /// The image to encode, taken from the request; nil when the copy was cancelled first.
    func start() -> CGImage? {
        lock.withLock {
            guard !cancelled, let image else { return nil }
            started = true
            self.image = nil
            return image
        }
    }

    func finish(_ payload: AnnotatedCopyClipboardPayload?) {
        lock.withLock { () -> CheckedContinuation<AnnotatedCopyClipboardPayload?, Never>? in
            defer { continuation = nil }
            return continuation
        }?.resume(returning: payload)
    }

    func cancel() {
        stop.set()
        lock.withLock { () -> CheckedContinuation<AnnotatedCopyClipboardPayload?, Never>? in
            cancelled = true
            guard !started else { return nil }
            image = nil
            defer { continuation = nil }
            return continuation
        }?.resume(returning: nil)
    }
}

/// Keeps the encoder's buffer alive until the `Data` that points into it is released.
private final class EncodedBytes: @unchecked Sendable {
    private var data: NSMutableData?
    init(_ data: NSMutableData) { self.data = data }
    func release() { data = nil }
}

/// Reads the pixels in order for the encoder, and nothing once the stop is set. `total` is the layout's
/// `bytesPerRow × height`; a last row without its padding reads as zeros past the pixels (the encoder never uses them).
private final class StoppableReader {
    let pixels: CFData
    let total: Int
    let stop: AnnotatedCopyClipboardStop
    var offset = 0
    init(_ pixels: CFData, total: Int, stop: AnnotatedCopyClipboardStop) {
        self.pixels = pixels
        self.total = total
        self.stop = stop
    }
    func read(into buffer: UnsafeMutableRawPointer, count: Int) -> Int {
        guard !stop.isSet else { return 0 }
        let length = min(count, total - offset)
        guard length > 0, let base = CFDataGetBytePtr(pixels) else { return 0 }
        let present = max(0, min(length, CFDataGetLength(pixels) - offset))
        memcpy(buffer, base + offset, present)
        memset(buffer + present, 0, length - present)
        offset += length
        return length
    }
    func skip(_ count: off_t) -> off_t {
        let length = max(0, min(Int(count), total - offset))
        offset += length
        return off_t(length)
    }
}
