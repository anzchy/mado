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
    /// Inclusive source-row anchors. They survive a band temporarily hiding either edge.
    private var cropRows: ClosedRange<Int>?
    public var crop: CropRect? {
        didSet {
            guard let crop else { cropRows = nil; return }
            let runs = cutoutRuns()
            let first = Self.sourceRow(atJoined: crop.y, runs: runs)
            let last = Self.sourceRow(atJoined: crop.y + crop.height - 1, runs: runs)
            cropRows = first...last
        }
    }
    public private(set) var cutouts: [Cutout] = []

    public init(orientation: Orientation = .up, crop: CropRect? = nil) {
        self.orientation = orientation
        self.crop = crop
        self.cropRows = crop.map { $0.y...($0.y + $0.height - 1) }
    }

    /// Source rows spanning the Crop before Cut-outs are applied, exclusive at the end.
    public var cropSourceRows: Range<Int>? {
        cropRows.map { $0.lowerBound..<($0.upperBound + 1) }
    }

    @discardableResult
    public mutating func addCutout(top: Int, bottom: Int, sourceWidth: Int, sourceHeight: Int,
                                   id: UUID = UUID()) throws -> Cutout {
        let size = orientation.orientedSize(width: sourceWidth, height: sourceHeight)
        let height = size.height
        precondition(height > 0 && size.width > 0)
        let band = Cutout(id: id, top: min(max(top, 0), height), bottom: min(max(bottom, 0), height))
        guard !cutouts.contains(where: { $0.id == id }) else { throw CutoutFailure.duplicateIdentity }
        guard band.top < band.bottom else { throw CutoutFailure.emptyOrInverted }
        var updated = self
        updated.cutouts.append(band)
        guard updated.joinedSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight).height > 0 else {
            throw CutoutFailure.noRowsRemaining
        }
        try updated.mapCrop(from: self, orientedWidth: size.width, orientedHeight: height)
        self = updated
        return band
    }

    public mutating func removeCutout(id: UUID, sourceWidth: Int, sourceHeight: Int) throws {
        guard let index = cutouts.firstIndex(where: { $0.id == id }) else { throw CutoutFailure.unknownIdentity }
        let size = orientation.orientedSize(width: sourceWidth, height: sourceHeight)
        let height = size.height
        var updated = self
        updated.cutouts.remove(at: index)
        try updated.mapCrop(from: self, orientedWidth: size.width, orientedHeight: height)
        self = updated
    }

    public func reorienting(to orientation: Orientation, sourceWidth: Int,
                            sourceHeight: Int) throws -> EditRecipe {
        precondition(sourceWidth > 0 && sourceHeight > 0)
        if cutouts.isEmpty {
            return EditRecipe(orientation: orientation,
                              crop: crop?.transformed(from: self.orientation, to: orientation,
                                                      sourceWidth: sourceWidth, sourceHeight: sourceHeight))
        }
        guard self.orientation.quarterTurns.isMultiple(of: 2) == orientation.quarterTurns.isMultiple(of: 2)
        else { throw CutoutFailure.axesWouldSwap }
        let size = self.orientation.orientedSize(width: sourceWidth, height: sourceHeight)
        let origin = CropRect(fromX: 0, fromY: 0, toX: 1, toY: 1,
                              imageWidth: size.width, imageHeight: size.height)
            .transformed(from: self.orientation, to: orientation,
                         sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        let flipX = origin.x == size.width - 1
        let flipY = origin.y == size.height - 1
        var updated = EditRecipe(orientation: orientation)
        updated.cutouts = cutouts.map {
            Cutout(id: $0.id, top: flipY ? size.height - $0.bottom : $0.top,
                   bottom: flipY ? size.height - $0.top : $0.bottom)
        }
        if let crop {
            let joinedHeight = joinedSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight).height
            updated.crop = CropRect(fromX: flipX ? size.width - crop.x - crop.width : crop.x,
                                    fromY: flipY ? joinedHeight - crop.y - crop.height : crop.y,
                                    toX: flipX ? size.width - crop.x : crop.x + crop.width,
                                    toY: flipY ? joinedHeight - crop.y : crop.y + crop.height,
                                    imageWidth: size.width, imageHeight: joinedHeight)
            if let cropRows {
                updated.cropRows = flipY
                    ? (size.height - cropRows.upperBound - 1)...(size.height - cropRows.lowerBound - 1)
                    : cropRows
            }
        }
        return updated
    }

    public func joinedSize(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let size = orientation.orientedSize(width: sourceWidth, height: sourceHeight)
        return (size.width, size.height - cutoutRuns().reduce(0) { $0 + $1.bottom - $1.top })
    }

    public func cutoutRuns() -> [CutoutRun] {
        var runs: [CutoutRun] = []
        for band in cutouts.sorted(by: { ($0.top, $0.bottom) < ($1.top, $1.bottom) }) {
            if let last = runs.last, band.top <= last.bottom {
                runs[runs.count - 1] = CutoutRun(top: last.top, bottom: max(last.bottom, band.bottom),
                                                ids: last.ids + [band.id])
            } else {
                runs.append(CutoutRun(top: band.top, bottom: band.bottom, ids: [band.id]))
            }
        }
        return runs
    }

    private mutating func mapCrop(from old: EditRecipe, orientedWidth: Int, orientedHeight: Int) throws {
        guard let crop = old.crop else { return }
        let oldRuns = old.cutoutRuns()
        let newRuns = cutoutRuns()
        let first = old.cropRows?.lowerBound ?? Self.sourceRow(atJoined: crop.y, runs: oldRuns)
        let last = old.cropRows?.upperBound ?? Self.sourceRow(atJoined: crop.y + crop.height - 1, runs: oldRuns)
        let start = Self.keptBefore(first, runs: newRuns)
        let end = Self.keptBefore(last + 1, runs: newRuns)
        guard end > start else { throw CutoutFailure.cropWouldBeEmpty }
        self.crop = CropRect(fromX: crop.x, fromY: start, toX: crop.x + crop.width, toY: end,
                             imageWidth: orientedWidth,
                             imageHeight: orientedHeight - newRuns.reduce(0) { $0 + $1.bottom - $1.top })
        cropRows = first...last
    }

    private static func sourceRow(atJoined row: Int, runs: [CutoutRun]) -> Int {
        var start = 0, joined = 0
        for run in runs {
            let length = run.top - start
            if row < joined + length { return start + row - joined }
            joined += length
            start = run.bottom
        }
        return start + row - joined
    }

    private static func keptBefore(_ boundary: Int, runs: [CutoutRun]) -> Int {
        boundary - runs.reduce(0) { total, run in
            total + max(0, min(boundary, run.bottom) - run.top)
        }
    }

    public static let identity = EditRecipe()
    public var isIdentity: Bool { self == .identity }

    /// Static images only (ADR-0007): GIF, PDF and RAW are not edited, nor is an image of unknown format.
    public static func isEditable(formatIdentifier: String?) -> Bool {
        guard let formatIdentifier, let type = UTType(formatIdentifier), type.conforms(to: .image) else { return false }
        return ![UTType.gif, .pdf, .rawImage].contains { type.conforms(to: $0) }
    }
}
