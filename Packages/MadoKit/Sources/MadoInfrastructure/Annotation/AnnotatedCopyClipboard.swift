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

    /// Stub-For: i1237-WI-3 (#1237 fix2): where the stoppable reader takes an image's pixels from.
    enum PixelSource: Equatable, Sendable {
        case direct
        case drawn
    }

    /// Stub-For: i1237-WI-3: pixels laid out as `layout` says, and where they came from.
    struct StoppablePixels {
        let bytes: CFData
        let layout: CGImage
        let source: PixelSource
    }

    /// Stub-For: i1237-WI-3: signature only; nothing calls it yet.
    static func stoppablePixels(_ image: CGImage) -> StoppablePixels? { nil }

    /// fix1 M2: the same pixels, read by the encoder row by row through a provider that hands over nothing once
    /// `stop` is set. ImageIO's PNG encoder then ends within about a millisecond (measured: a 4.1 s 9000×6700 encode
    /// stopped after 0.43 s returned 0.000 s later) — with a truncated file, which the caller discards because `stop`
    /// is set. A refusing output consumer does not help: ImageIO writes the whole file in one call at the end
    /// (measured). nil keeps the image as it is (no stop asked for, or pixels that cannot be read directly). Internal
    /// for the tests: only a cropped image makes CoreGraphics skip through the reader (measured), and a copy never crops it.
    static func stoppable(_ image: CGImage, stop: AnnotatedCopyClipboardStop?) -> CGImage? {
        guard let stop, let space = image.colorSpace, let pixels = image.dataProvider?.data,
              CFDataGetLength(pixels) >= image.bytesPerRow * image.height else { return nil }
        let reader = StoppableReader(pixels, stop: stop)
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
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                       bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: image.decode,
                       shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }
}

/// fix1 M2: at most one clipboard encode runs at a time, on its own serial queue (never a cooperative thread). A
/// cancelled copy stops its running encode early and never starts one that is still waiting.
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
        let stop = AnnotatedCopyClipboardStop()
        let events = events, queue = queue
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !stop.isSet else {
                        events?(.skipped)
                        return continuation.resume(returning: nil)
                    }
                    events?(.started)
                    let payload = AnnotatedCopyClipboard.payload(for: image, limit: limit, stop: stop)
                    events?(.finished(stopped: stop.isSet))
                    continuation.resume(returning: stop.isSet ? nil : payload)
                }
            }
        } onCancel: {
            stop.set()
        }
    }
}

/// Keeps the encoder's buffer alive until the `Data` that points into it is released.
private final class EncodedBytes: @unchecked Sendable {
    private var data: NSMutableData?
    init(_ data: NSMutableData) { self.data = data }
    func release() { data = nil }
}

/// Reads the pixels in order for the encoder, and nothing once the stop is set.
private final class StoppableReader {
    let pixels: CFData
    let stop: AnnotatedCopyClipboardStop
    var offset = 0
    init(_ pixels: CFData, stop: AnnotatedCopyClipboardStop) {
        self.pixels = pixels
        self.stop = stop
    }
    func read(into buffer: UnsafeMutableRawPointer, count: Int) -> Int {
        guard !stop.isSet else { return 0 }
        let length = min(count, CFDataGetLength(pixels) - offset)
        guard length > 0, let base = CFDataGetBytePtr(pixels) else { return 0 }
        memcpy(buffer, base + offset, length)
        offset += length
        return length
    }
    func skip(_ count: off_t) -> off_t {
        let length = min(Int(count), CFDataGetLength(pixels) - offset)
        offset += max(0, length)
        return off_t(max(0, length))
    }
}
