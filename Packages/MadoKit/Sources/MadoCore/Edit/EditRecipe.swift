import Foundation

/// P5-03 (#1048, GLOSSARY): the rotation in 90° steps combined with an optional mirror flip of the current image;
/// eight values. The source is mirrored left-to-right first (when `isMirrored`), then turned clockwise
/// `quarterTurns` times.
public struct Orientation: Hashable, Sendable, CaseIterable {
    /// Clockwise quarter turns, 0…3.
    public let quarterTurns: Int
    /// A left-to-right mirror of the source, applied before the turns.
    public let isMirrored: Bool

    public init(quarterTurns: Int, isMirrored: Bool = false) {
        self.quarterTurns = quarterTurns
        self.isMirrored = isMirrored
    }

    public static let up = Orientation(quarterTurns: 0)
    public static var allCases: [Orientation] { [] }

    /// The image turned 90° clockwise.
    public func rotatedRight() -> Orientation { self }
    /// The image turned 90° counter-clockwise.
    public func rotatedLeft() -> Orientation { self }

    /// The EXIF orientation value (1…8) that draws the source this way.
    public var exifValue: Int { 1 }

    /// The size of the image after this orientation.
    public func orientedSize(width: Int, height: Int) -> (width: Int, height: Int) { (width, height) }
}

/// P5-03 (#1048, GLOSSARY): the non-destructive changes the viewer applies to the current image. This ticket holds
/// the Orientation; the rectangular Crop follows in a later ticket. Not kept across closing the window (ADR-0007).
public struct EditRecipe: Hashable, Sendable {
    public var orientation: Orientation

    public init(orientation: Orientation = .up) { self.orientation = orientation }

    public static let identity = EditRecipe()
    public var isIdentity: Bool { false }

    /// Static images only (ADR-0007): GIF, PDF and RAW are not edited, nor is an image of unknown format.
    public static func isEditable(formatIdentifier: String?) -> Bool { false }
}
