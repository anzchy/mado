/// A half-open whole-pixel rectangle in the top-left coordinates of the oriented image.
public struct CropRect: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(fromX: Int, fromY: Int, toX: Int, toY: Int, imageWidth: Int, imageHeight: Int) {
        precondition(imageWidth > 0 && imageHeight > 0, "A crop needs a nonempty image")
        let left = Self.bound(min(fromX, toX), limit: imageWidth)
        let right = Self.bound(max(fromX, toX), limit: imageWidth)
        let top = Self.bound(min(fromY, toY), limit: imageHeight)
        let bottom = Self.bound(max(fromY, toY), limit: imageHeight)
        self.x = min(left, imageWidth - 1)
        self.y = min(top, imageHeight - 1)
        self.width = max(1, right - x)
        self.height = max(1, bottom - y)
    }

    private static func bound(_ value: Int, limit: Int) -> Int { min(max(0, value), limit) }

    public func transformed(from old: Orientation, to new: Orientation,
                            sourceWidth: Int, sourceHeight: Int) -> CropRect {
        self
    }
}
