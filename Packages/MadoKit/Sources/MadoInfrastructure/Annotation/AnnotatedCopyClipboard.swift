import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// Stub-For: i1237-WI-2 (#1237, EDIT-08): signatures only; nothing calls them yet.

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
    public init() {}
    public var isSet: Bool { false }
    public func set() {}
}

/// #1237: encodes an Annotated Copy for the clipboard.
public enum AnnotatedCopyClipboard {
    public static let pasteboardLimit = 0

    public static func payload(for image: CGImage, limit: Int = pasteboardLimit,
                               stop: AnnotatedCopyClipboardStop? = nil) -> AnnotatedCopyClipboardPayload? { nil }
}

/// #1237 fix1 M2: runs clipboard encodes one at a time.
public final class AnnotatedCopyClipboardEncoder: Sendable {
    public enum Event: Equatable, Sendable {
        case started
        case finished(stopped: Bool)
        case skipped
    }

    public static let shared = AnnotatedCopyClipboardEncoder()

    public init(events: (@Sendable (Event) -> Void)? = nil) {}

    public func payload(for image: CGImage, limit: Int = AnnotatedCopyClipboard.pasteboardLimit) async -> AnnotatedCopyClipboardPayload? { nil }
}
