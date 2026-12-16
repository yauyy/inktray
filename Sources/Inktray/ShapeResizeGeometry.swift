import AppKit

/// Geometry for the newest rectangle or ellipse. Handle coordinates use a
/// flipped view, with the top edge at minY.
enum ShapeResizeGeometry {
    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        fileprivate var directions: (x: CGFloat, y: CGFloat) {
            switch self {
            case .topLeft: (-1, -1)
            case .top: (0, -1)
            case .topRight: (1, -1)
            case .right: (1, 0)
            case .bottomRight: (1, 1)
            case .bottom: (0, 1)
            case .bottomLeft: (-1, 1)
            case .left: (-1, 0)
            }
        }

        fileprivate func center(in rect: CGRect) -> CGPoint {
            let (x, y) = directions
            return CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        }

        @MainActor var cursor: NSCursor {
            let position: NSCursor.FrameResizePosition = switch self {
            case .topLeft: .topLeft
            case .top: .top
            case .topRight: .topRight
            case .right: .right
            case .bottomRight: .bottomRight
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .left: .left
            }
            return .frameResize(position: position, directions: .all)
        }
    }

    static func grip(at point: CGPoint, in rect: CGRect) -> Handle? {
        guard !rect.isEmpty else { return nil }
        let closestGrip = Handle.allCases
            .filter { gripHitRect(for: $0, in: rect).contains(point) }
            .min { first, second in
                let a = first.center(in: rect), b = second.center(in: rect)
                return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
            }
        return closestGrip
    }

    static func handle(at point: CGPoint, in rect: CGRect) -> Handle? {
        guard !rect.isEmpty else { return nil }
        if let closestGrip = grip(at: point, in: rect) { return closestGrip }

        // The straight parts of the outline can also be dragged.
        return edgeRegions(in: rect)
            .filter { $0.rect.contains(point) }
            .min { first, second in
                hypot(first.rect.midX - point.x, first.rect.midY - point.y) <
                    hypot(second.rect.midX - point.x, second.rect.midY - point.y)
            }?.handle
    }

    /// Register the strips first so the handle cursors take priority at corners.
    static func cursorRegions(in rect: CGRect) -> [(rect: CGRect, handle: Handle)] {
        guard !rect.isEmpty else { return [] }
        return edgeRegions(in: rect) + Handle.allCases.map { (gripHitRect(for: $0, in: rect), $0) }
    }

    private static func edgeRegions(in rect: CGRect) -> [(rect: CGRect, handle: Handle)] {
        let band: CGFloat = 4
        return [
            (CGRect(x: rect.minX, y: rect.minY - band, width: rect.width, height: band * 2), .top),
            (CGRect(x: rect.minX, y: rect.maxY - band, width: rect.width, height: band * 2), .bottom),
            (CGRect(x: rect.minX - band, y: rect.minY, width: band * 2, height: rect.height), .left),
            (CGRect(x: rect.maxX - band, y: rect.minY, width: band * 2, height: rect.height), .right)
        ]
    }

    private static func gripHitRect(for handle: Handle, in rect: CGRect) -> CGRect {
        let center = handle.center(in: rect)
        let reach = handleSide(in: rect) / 2 + 4
        return CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
    }

    /// Use the initial rectangle and the current pointer delta so that clicking
    /// near a grip, or toggling Shift during a drag, is independent of event count.
    static func resizedRect(from rect: CGRect, handle: Handle, delta: CGSize, constrainedTo bounds: CGRect,
                            preservingAspectRatio: Bool, minimumSide: CGFloat = 4) -> CGRect {
        guard !rect.isEmpty, bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect), delta != .zero else { return rect }
        let x = Dimension(origin: rect.minX, length: rect.width, direction: handle.directions.x)
        let y = Dimension(origin: rect.minY, length: rect.height, direction: handle.directions.y)
        let widthLimit = x.lengthLimit(in: bounds.minX...bounds.maxX)
        let heightLimit = y.lengthLimit(in: bounds.minY...bounds.maxY)
        let width: CGFloat
        let height: CGFloat
        if preservingAspectRatio {
            let horizontal = x.direction * x.length
            let vertical = y.direction * y.length
            let distanceSquared = horizontal * horizontal + vertical * vertical
            let projectedDelta = (horizontal * delta.width + vertical * delta.height) / distanceSquared
            let minimumScale = min(1, minimumSide / min(x.length, y.length))
            let maximumScale = min(widthLimit / x.length, heightLimit / y.length)
            let scale = min(maximumScale, max(minimumScale, 1 + projectedDelta))
            width = rect.width * scale
            height = rect.height * scale
        } else {
            width = x.freeLength(delta: delta.width, limit: widthLimit, minimumSide: minimumSide)
            height = y.freeLength(delta: delta.height, limit: heightLimit, minimumSide: minimumSide)
        }
        return CGRect(x: x.origin(for: width), y: y.origin(for: height), width: width, height: height)
    }

    @MainActor static func drawHandles(in rect: CGRect) {
        guard !rect.isEmpty else { return }
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.85).setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1
        outline.setLineDash([3, 3], count: 2, phase: 0)
        outline.stroke()

        let side = handleSide(in: rect)
        let midpointSpacing = 3 * side
        for handle in Handle.allCases {
            let (x, y) = handle.directions
            if (x == 0 && rect.width < midpointSpacing) || (y == 0 && rect.height < midpointSpacing) { continue }
            let center = handle.center(in: rect)
            let grip = NSBezierPath(roundedRect: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                                    xRadius: 1.5, yRadius: 1.5)
            NSColor.windowBackgroundColor.setFill()
            grip.fill()
            accent.setStroke()
            grip.lineWidth = 1
            grip.stroke()
        }
    }

    private static func handleSide(in rect: CGRect) -> CGFloat {
        min(7, max(4, min(rect.width, rect.height) / 4))
    }

    private struct Dimension {
        let origin: CGFloat
        let length: CGFloat
        let direction: CGFloat
        private var anchorFraction: CGFloat { (1 - direction) / 2 }
        private var anchor: CGFloat { origin + anchorFraction * length }

        func origin(for newLength: CGFloat) -> CGFloat {
            anchor - anchorFraction * newLength
        }

        func lengthLimit(in bounds: ClosedRange<CGFloat>) -> CGFloat {
            let before = anchor - bounds.lowerBound
            let after = bounds.upperBound - anchor
            if direction < 0 { return max(length, before) }
            if direction > 0 { return max(length, after) }
            return max(length, min(before, after) * 2)
        }

        func freeLength(delta: CGFloat, limit: CGFloat, minimumSide: CGFloat) -> CGFloat {
            min(limit, max(min(length, minimumSide), length + direction * delta))
        }
    }
}
