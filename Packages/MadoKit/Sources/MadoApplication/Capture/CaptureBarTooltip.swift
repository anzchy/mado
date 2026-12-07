import CoreGraphics

/// The Capture Bar's own tooltip (#985, CAP-01): the bar is a non-activating panel of an accessory helper, where
/// AppKit shows no `toolTip`, so the helper draws one. What it says and where it goes (state 37, `capture-bar.html`
/// `.tooltip`, `?hover=region`): the control's name and its shortcut, the left edge under the control's, 10 pt below.
public enum CaptureBarTooltip {
    /// How long the pointer rests on a control before the tooltip shows.
    public static let showDelay: Double = 0  // stub (#985 WI-1)
    /// The space between the control and the tooltip (capture-bar.html: `r.bottom + 10`).
    public static let gap: CGFloat = 0  // stub (#985 WI-1)

    /// The text of one tooltip: the control's name, then its shortcut when one is set.
    public struct Content: Equatable, Sendable {
        public let name: String
        public let shortcut: String?

        /// An empty or blank shortcut means none.
        public init(name: String, shortcut: String?) {
            self.name = ""  // stub (#985 WI-1): no behaviour yet
            self.shortcut = nil
        }
    }

    /// The visible frame of the display the control is on: the one it overlaps most, else the nearest; frames with
    /// no area are ignored. Ties go to the earlier frame. Nil when no frame has an area.
    public static func visibleFrame(containing control: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        nil  // stub (#985 WI-1)
    }

    /// The tooltip's origin in screen coordinates (y up): under the control, or above it when there is no room
    /// below, kept inside the control's display. Without a display the unclamped place under the control.
    public static func origin(size: CGSize, control: CGRect, visibleFrames: [CGRect]) -> CGPoint {
        .zero  // stub (#985 WI-1)
    }
}
