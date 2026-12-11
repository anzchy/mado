import AppKit
import MadoCore

/// Geometry for a crop of the displayed output. Stored rectangles remain in full oriented source pixels.
enum ViewerCropOverlay {
    /// Each drag endpoint snaps to the nearest pixel boundary; an exact half goes toward the larger edge.
    /// CropRect sorts endpoints, clamps to full source bounds, and supplies the minimum 1×1 box.
    static func rectangle(from start: CGPoint, to end: CGPoint, frame: CanvasBackdropFrame,
                          existing: CropRect?, orientedSize: CGSize) -> CropRect {
        let offset = CGPoint(x: existing?.x ?? 0, y: existing?.y ?? 0)
        func edge(_ point: CGPoint) -> CGPoint {
            let local = frame.transform.viewToImage(point)
            return CGPoint(x: min(max(0, local.x.rounded(.toNearestOrAwayFromZero)), frame.sourceSize.width) + offset.x,
                           y: min(max(0, local.y.rounded(.toNearestOrAwayFromZero)), frame.sourceSize.height) + offset.y)
        }
        let first = edge(start), last = edge(end)
        let right = offset.x + frame.sourceSize.width, bottom = offset.y + frame.sourceSize.height
        // A zero-length drag on the far boundary selects the last visible source pixel.
        let firstX = first.x == last.x && first.x == right ? first.x - 1 : first.x
        let firstY = first.y == last.y && first.y == bottom ? first.y - 1 : first.y
        return CropRect(fromX: Int(firstX), fromY: Int(firstY), toX: Int(last.x), toY: Int(last.y),
                        imageWidth: Int(orientedSize.width), imageHeight: Int(orientedSize.height))
    }

    static func projected(_ rect: CropRect, frame: CanvasBackdropFrame, existing: CropRect?) -> CGRect {
        let x = rect.x - (existing?.x ?? 0), y = rect.y - (existing?.y ?? 0)
        let start = frame.transform.imageToView(CGPoint(x: x, y: y))
        let end = frame.transform.imageToView(CGPoint(x: x + rect.width, y: y + rect.height))
        return CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
    }
}
