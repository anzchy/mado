import AppKit
import MadoCore

/// Geometry for a crop of the displayed output. Stored rectangles remain in full oriented source pixels.
enum ViewerCropOverlay {
    enum Drag: CaseIterable {
        case northWest, north, northEast, east, southEast, south, southWest, west, move, new

        static let handles: [Drag] = [.northWest, .northEast, .southEast, .southWest,
                                      .north, .east, .south, .west]
    }

    static let dimAlpha: CGFloat = 0.5
    static let outsideLineAlpha: CGFloat = 0.55
    static let thirdsAlpha: CGFloat = 0.45
    static let lineWidth: CGFloat = 1
    static let handleSize: CGFloat = 10
    static let handleHitSize: CGFloat = 20

    static func fullSelection(frame: CanvasBackdropFrame, existing: CropRect?,
                              orientedSize: CGSize) -> CropRect {
        if let existing { return existing }
        return CropRect(fromX: 0, fromY: 0, toX: Int(frame.sourceSize.width),
                        toY: Int(frame.sourceSize.height), imageWidth: Int(orientedSize.width),
                        imageHeight: Int(orientedSize.height))
    }

    static func imageRect(frame: CanvasBackdropFrame) -> CGRect {
        let first = frame.transform.imageToView(.zero)
        let last = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width, y: frame.sourceSize.height))
        return CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y)
    }

    static func handlePoint(_ handle: Drag, rect: CGRect) -> CGPoint {
        let x: CGFloat
        let y: CGFloat
        switch handle {
        case .northWest, .west, .southWest: x = rect.minX
        case .north, .south: x = rect.midX
        default: x = rect.maxX
        }
        switch handle {
        case .northWest, .north, .northEast: y = rect.minY
        case .west, .east: y = rect.midY
        default: y = rect.maxY
        }
        return CGPoint(x: x, y: y)
    }

    /// A handle's target reaches half the hit size outward, and inward at most that and less than a quarter of the
    /// box's displayed side, so the inner half of any box always moves it (#1050 M1).
    static func hit(at point: CGPoint, selection: CGRect, image: CGRect) -> Drag? {
        let reach = handleHitSize / 2
        func within(_ value: CGFloat, edge: CGFloat, inward: CGFloat, side: CGFloat) -> Bool {
            let depth = (value - edge) * inward
            return depth >= -reach && depth <= reach && depth < side / 4
        }
        for handle in Drag.handles {
            let x: Bool = switch handle {
            case .northWest, .west, .southWest: within(point.x, edge: selection.minX, inward: 1, side: selection.width)
            case .northEast, .east, .southEast: within(point.x, edge: selection.maxX, inward: -1, side: selection.width)
            default: abs(point.x - selection.midX) <= reach
            }
            let y: Bool = switch handle {
            case .northWest, .north, .northEast: within(point.y, edge: selection.minY, inward: 1, side: selection.height)
            case .southWest, .south, .southEast: within(point.y, edge: selection.maxY, inward: -1, side: selection.height)
            default: abs(point.y - selection.midY) <= reach
            }
            if x && y { return handle }
        }
        if selection.contains(point) { return .move }
        return image.contains(point) ? .new : nil
    }

    static func dragged(_ initial: CropRect, operation: Drag, from start: CGPoint, to end: CGPoint,
                        frame: CanvasBackdropFrame, existing: CropRect?, orientedSize: CGSize) -> CropRect {
        if operation == .new {
            return rectangle(from: start, to: end, frame: frame, existing: existing,
                             orientedSize: orientedSize)
        }
        let first = frame.transform.viewToImage(start)
        let last = frame.transform.viewToImage(end)
        let dx = Int((last.x - first.x).rounded(.toNearestOrAwayFromZero))
        let dy = Int((last.y - first.y).rounded(.toNearestOrAwayFromZero))
        let minX = existing?.x ?? 0, minY = existing?.y ?? 0
        let maxX = minX + Int(frame.sourceSize.width), maxY = minY + Int(frame.sourceSize.height)
        func bound(_ value: Int, _ lower: Int, _ upper: Int) -> Int { min(max(value, lower), upper) }
        var left = initial.x, top = initial.y
        var right = initial.x + initial.width, bottom = initial.y + initial.height
        if operation == .move {
            left = bound(left + dx, minX, maxX - initial.width)
            top = bound(top + dy, minY, maxY - initial.height)
            right = left + initial.width
            bottom = top + initial.height
        } else {
            switch operation {
            case .northWest, .west, .southWest: left = bound(left + dx, minX, right - 1)
            case .northEast, .east, .southEast: right = bound(right + dx, left + 1, maxX)
            default: break
            }
            switch operation {
            case .northWest, .north, .northEast: top = bound(top + dy, minY, bottom - 1)
            case .southWest, .south, .southEast: bottom = bound(bottom + dy, top + 1, maxY)
            default: break
            }
        }
        return CropRect(fromX: left, fromY: top, toX: right, toY: bottom,
                        imageWidth: Int(orientedSize.width), imageHeight: Int(orientedSize.height))
    }

    static func nudged(_ initial: CropRect, dx: Int, dy: Int,
                       frame: CanvasBackdropFrame, existing: CropRect?, orientedSize: CGSize) -> CropRect {
        let minX = existing?.x ?? 0, minY = existing?.y ?? 0
        let maxX = minX + Int(frame.sourceSize.width) - initial.width
        let maxY = minY + Int(frame.sourceSize.height) - initial.height
        let left = min(max(initial.x + dx, minX), maxX)
        let top = min(max(initial.y + dy, minY), maxY)
        return CropRect(fromX: left, fromY: top, toX: left + initial.width, toY: top + initial.height,
                        imageWidth: Int(orientedSize.width), imageHeight: Int(orientedSize.height))
    }

    static func draw(selection: CGRect, image: CGRect, dragging: Bool) {
        guard selection.width > 0, selection.height > 0 else { return }
        NSColor.black.withAlphaComponent(dimAlpha).setFill()
        for region in [
            CGRect(x: image.minX, y: image.minY, width: image.width, height: max(0, selection.minY - image.minY)),
            CGRect(x: image.minX, y: selection.maxY, width: image.width, height: max(0, image.maxY - selection.maxY)),
            CGRect(x: image.minX, y: selection.minY, width: max(0, selection.minX - image.minX), height: selection.height),
            CGRect(x: selection.maxX, y: selection.minY, width: max(0, image.maxX - selection.maxX), height: selection.height),
        ] {
            guard !region.isEmpty else { continue }
            NSBezierPath(rect: region.intersection(image)).fill()
        }
        NSColor.black.withAlphaComponent(outsideLineAlpha).setStroke()
        let outer = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        outer.lineWidth = lineWidth
        outer.stroke()
        NSColor.white.setStroke()
        let inner = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        inner.lineWidth = lineWidth
        inner.stroke()
        if dragging {
            NSColor.white.withAlphaComponent(thirdsAlpha).setStroke()
            for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                let vertical = NSBezierPath()
                let x = selection.minX + selection.width * fraction
                vertical.move(to: CGPoint(x: x, y: selection.minY))
                vertical.line(to: CGPoint(x: x, y: selection.maxY))
                vertical.lineWidth = lineWidth
                vertical.stroke()
                let horizontal = NSBezierPath()
                let y = selection.minY + selection.height * fraction
                horizontal.move(to: CGPoint(x: selection.minX, y: y))
                horizontal.line(to: CGPoint(x: selection.maxX, y: y))
                horizontal.lineWidth = lineWidth
                horizontal.stroke()
            }
        }
        NSColor.white.setFill()
        NSColor.black.withAlphaComponent(outsideLineAlpha).setStroke()
        for handle in Drag.handles {
            let centre = handlePoint(handle, rect: selection)
            let square = CGRect(x: centre.x - handleSize / 2, y: centre.y - handleSize / 2,
                                width: handleSize, height: handleSize)
            let path = NSBezierPath(roundedRect: square, xRadius: 2, yRadius: 2)
            path.fill()
            path.lineWidth = lineWidth
            path.stroke()
        }
    }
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
