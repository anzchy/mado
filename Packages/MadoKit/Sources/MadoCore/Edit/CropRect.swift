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
        precondition(sourceWidth > 0 && sourceHeight > 0, "A crop needs a nonempty image")
        let corners = [(x, y), (x + width, y), (x, y + height), (x + width, y + height)]
        let moved = corners.map { point -> (Int, Int) in
            let (sourceX, sourceY) = Self.sourcePoint(point, orientation: old,
                                                       width: sourceWidth, height: sourceHeight)
            return Self.displayPoint((sourceX, sourceY), orientation: new,
                                     width: sourceWidth, height: sourceHeight)
        }
        let xs = moved.map(\.0), ys = moved.map(\.1)
        let size = new.orientedSize(width: sourceWidth, height: sourceHeight)
        return CropRect(fromX: xs.min()!, fromY: ys.min()!, toX: xs.max()!, toY: ys.max()!,
                        imageWidth: size.width, imageHeight: size.height)
    }

    private static func sourcePoint(_ point: (Int, Int), orientation: Orientation,
                                    width: Int, height: Int) -> (Int, Int) {
        let (x, y) = point
        let unturned: (Int, Int)
        switch orientation.quarterTurns {
        case 0: unturned = (x, y)
        case 1: unturned = (y, height - x)
        case 2: unturned = (width - x, height - y)
        default: unturned = (width - y, x)
        }
        return (orientation.isMirrored ? width - unturned.0 : unturned.0, unturned.1)
    }

    private static func displayPoint(_ point: (Int, Int), orientation: Orientation,
                                     width: Int, height: Int) -> (Int, Int) {
        let x = orientation.isMirrored ? width - point.0 : point.0
        let y = point.1
        switch orientation.quarterTurns {
        case 0: return (x, y)
        case 1: return (height - y, x)
        case 2: return (width - x, height - y)
        default: return (y, width - x)
        }
    }
}
