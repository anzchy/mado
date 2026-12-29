import Foundation
import UniformTypeIdentifiers

/// P5-03 (#1048, GLOSSARY): the rotation in 90° steps combined with an optional mirror flip of the current image;
/// eight values. The source is mirrored left-to-right first (when `isMirrored`), then turned clockwise
/// `quarterTurns` times.
public struct Orientation: Hashable, Sendable, CaseIterable {
    /// Clockwise quarter turns, 0…3.
    public let quarterTurns: Int
    /// A left-to-right mirror of the source, applied before the turns.
    public let isMirrored: Bool

    public init(quarterTurns: Int, isMirrored: Bool = false) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.isMirrored = isMirrored
    }

    public static let up = Orientation(quarterTurns: 0)
    public static var allCases: [Orientation] {
        [false, true].flatMap { mirrored in (0..<4).map { Orientation(quarterTurns: $0, isMirrored: mirrored) } }
    }

    /// The image turned 90° clockwise.
    public func rotatedRight() -> Orientation { Orientation(quarterTurns: quarterTurns + 1, isMirrored: isMirrored) }
    /// The image turned 90° counter-clockwise.
    public func rotatedLeft() -> Orientation { Orientation(quarterTurns: quarterTurns - 1, isMirrored: isMirrored) }

    /// Mirror the image left-to-right as it is currently displayed. The stored mirror is applied before rotation,
    /// so a horizontal screen-axis flip after a quarter turn also changes the stored turn by 180°.
    public func flippedHorizontally() -> Orientation {
        Orientation(quarterTurns: quarterTurns + (quarterTurns.isMultiple(of: 2) ? 0 : 2), isMirrored: !isMirrored)
    }

    /// Mirror the image top-to-bottom as it is currently displayed.
    public func flippedVertically() -> Orientation {
        Orientation(quarterTurns: quarterTurns + (quarterTurns.isMultiple(of: 2) ? 2 : 0), isMirrored: !isMirrored)
    }

    /// The EXIF orientation value (1…8) that draws the source this way.
    public var exifValue: Int { (isMirrored ? [2, 7, 4, 5] : [1, 6, 3, 8])[quarterTurns] }

    /// The size of the image after this orientation.
    public func orientedSize(width: Int, height: Int) -> (width: Int, height: Int) {
        quarterTurns.isMultiple(of: 2) ? (width, height) : (height, width)
    }
}

/// P5-03 (#1048, #1050, GLOSSARY): non-destructive Orientation and Crop for the shown image.
/// Not kept across closing the window (ADR-0007).
public struct EditRecipe: Hashable, Sendable {
    public private(set) var orientation: Orientation
    public var crop: CropRect?
    public private(set) var cutouts: [Cutout] = []

    public init(orientation: Orientation = .up, crop: CropRect? = nil) {
        self.orientation = orientation
        self.crop = crop
    }

    public func reoriented(to orientation: Orientation, sourceWidth: Int, sourceHeight: Int) -> EditRecipe {
        EditRecipe(orientation: orientation,
                   crop: crop?.transformed(from: self.orientation, to: orientation,
                                           sourceWidth: sourceWidth, sourceHeight: sourceHeight))
    }

    @discardableResult
    public mutating func addCutout(top: Int, bottom: Int, sourceWidth: Int, sourceHeight: Int,
                                   id: UUID = UUID()) throws -> Cutout {
        return Cutout(id: id, top: top, bottom: bottom)
    }

    public mutating func removeCutout(id: UUID, sourceWidth: Int, sourceHeight: Int) throws {
        // Stub-For: i992-WI-1
    }

    public func reorienting(to orientation: Orientation, sourceWidth: Int,
                            sourceHeight: Int) throws -> EditRecipe {
        return self
    }

    public func joinedSize(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        return orientation.orientedSize(width: sourceWidth, height: sourceHeight)
    }

    public static let identity = EditRecipe()
    public var isIdentity: Bool { self == .identity }

    /// Static images only (ADR-0007): GIF, PDF and RAW are not edited, nor is an image of unknown format.
    public static func isEditable(formatIdentifier: String?) -> Bool {
        guard let formatIdentifier, let type = UTType(formatIdentifier), type.conforms(to: .image) else { return false }
        return ![UTType.gif, .pdf, .rawImage].contains { type.conforms(to: $0) }
    }
}
