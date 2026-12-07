import CoreGraphics
import Foundation

/// The Capture Bar's own tooltip (#985, CAP-01): the bar is a non-activating panel of an accessory helper, where
/// AppKit shows no `toolTip`, so the helper draws one. What it says and where it goes (state 37, `capture-bar.html`
/// `.tooltip`, `?hover=region`): the control's name and its shortcut, the left edge under the control's, 10 pt below.
public enum CaptureBarTooltip {
    /// How long the pointer rests on a control before the tooltip shows.
    public static let showDelay: Double = 0.5
    /// The space between the control and the tooltip (capture-bar.html: `r.bottom + 10`).
    public static let gap: CGFloat = 10

    /// The text of one tooltip: the control's name, then its shortcut when one is set.
    public struct Content: Equatable, Sendable {
        public let name: String
        public let shortcut: String?

        /// An empty or blank shortcut means none; any other is kept as given.
        public init(name: String, shortcut: String?) {
            self.name = name
            self.shortcut = shortcut.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
    }

    /// The visible frame of the display the control is on: the one it overlaps most, else the nearest to the
    /// control's centre; frames with no area are ignored. Ties go to the earlier frame. Nil when no frame has an area.
    public static func visibleFrame(containing control: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        let frames = visibleFrames.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        func area(_ frame: CGRect) -> CGFloat {
            let shared = frame.intersection(control)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        // `max(by:)` and `min(by:)` keep the first of equal elements.
        if let most = frames.max(by: { area($0) < area($1) }), area(most) > 0 { return most }
        func distance(_ frame: CGRect) -> CGFloat {
            let dx = max(frame.minX - control.midX, 0, control.midX - frame.maxX)
            let dy = max(frame.minY - control.midY, 0, control.midY - frame.maxY)
            return dx * dx + dy * dy
        }
        return frames.min { distance($0) < distance($1) }
    }

    /// The tooltip's origin for a control on a bar (#985 fix1 M2): placed by the control, kept on the bar's display
    /// (the one `visibleFrame(containing: bar, in:)` picks), so on a bar across two displays every control's tooltip
    /// stays on the same one.
    public static func origin(size: CGSize, control: CGRect, bar: CGRect, visibleFrames: [CGRect]) -> CGPoint {
        origin(size: size, control: control, display: visibleFrame(containing: bar, in: visibleFrames))
    }

    /// The tooltip's origin in screen coordinates (y up): under the control, or above it when there is no room
    /// below, kept inside the control's display (the low edge wins when it does not fit). Without a display the
    /// unclamped place under the control.
    public static func origin(size: CGSize, control: CGRect, visibleFrames: [CGRect]) -> CGPoint {
        origin(size: size, control: control, display: visibleFrame(containing: control, in: visibleFrames))
    }

    private static func origin(size: CGSize, control: CGRect, display: CGRect?) -> CGPoint {
        let below = CGPoint(x: control.minX, y: control.minY - gap - size.height)
        guard let frame = display else { return below }
        let y = below.y < frame.minY ? control.maxY + gap : below.y
        func fit(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(value, max(low, high))) }
        return CGPoint(x: fit(below.x, frame.minX, frame.maxX - size.width),
                       y: fit(y, frame.minY, frame.maxY - size.height))
    }
}
