import CoreGraphics

/// A shift is in whole pixels of the oriented image; positive moves the lower part right.
enum CutoutSeamAlignment: Equatable {
    case aligned(shift: Int)
    case noShiftNeeded
    case notAligned
}

enum CutoutSeamDetector {
    /// `above` and `below` are the kept source-row limits immediately adjacent to `band`.
    static func detect(
        in image: CGImage,
        band: Range<Int>,
        above: Range<Int>,
        below: Range<Int>,
        backingScale: CGFloat
    ) -> CutoutSeamAlignment {
        .notAligned
    }
}
