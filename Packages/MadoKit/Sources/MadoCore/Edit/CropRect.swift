/// A half-open whole-pixel rectangle in the top-left coordinates of the oriented image.
public struct CropRect: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(fromX: Int, fromY: Int, toX: Int, toY: Int, imageWidth: Int, imageHeight: Int) {
        self.x = 0
        self.y = 0
        self.width = 0
        self.height = 0
    }

    public func transformed(from old: Orientation, to new: Orientation,
                            sourceWidth: Int, sourceHeight: Int) -> CropRect {
        self
    }
}
