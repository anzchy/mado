import AppKit

/// #1221: the accessibility display settings the Result HUD and the strip's spinner follow.
public struct AnnotateDisplayOptions: Equatable, Sendable {
    public var reduceMotion: Bool
    public var reduceTransparency: Bool
    public var increaseContrast: Bool
    public init(reduceMotion: Bool = false, reduceTransparency: Bool = false, increaseContrast: Bool = false) {
        self.reduceMotion = reduceMotion; self.reduceTransparency = reduceTransparency; self.increaseContrast = increaseContrast
    }
    @MainActor public static var system: Self { Self() }
}

/// #1221 (P7-11, EDIT-07, EDIT-08): page 39's Result HUD (stub; Stub-For: i1221-WI-1).
@MainActor public final class AnnotateResultHUD: NSView {
    public enum Kind: Equatable, Sendable {
        case copied
        public var lifetime: TimeInterval { 0 }
    }
    public static let side: CGFloat = 148
    public let kind: Kind
    public let title: String
    public var displayOptions: () -> AnnotateDisplayOptions = { .system }
    public var announce: (String) -> Void = { _ in }

    public init(kind: Kind, title: String? = nil) {
        self.kind = kind
        self.title = title ?? ""
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    public static func frame(in size: CGSize) -> CGRect { .zero }
    public func present(animated: Bool) {}
    public func dismiss(animated: Bool) {}
    public static var fadeDuration: TimeInterval { 0 }

    var showsBlur: Bool { false }
    var tintAlpha: CGFloat { 0 }
    var borderWidth: CGFloat { 0 }
    public var titleField: NSTextField? { nil }
    private(set) var lastFadeDuration: TimeInterval?
}
