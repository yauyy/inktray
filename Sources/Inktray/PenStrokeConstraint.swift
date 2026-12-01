import CoreGraphics

/// Samples a pen stroke in image pixels, settling each locked segment when Shift is released.
struct PenStrokeConstraint {
    private enum Axis { case horizontal, vertical }

    private struct LockedSegment {
        let anchor: CGPoint
        let pointerOrigin: CGPoint
        var axis: Axis?
        var hasEndpoint = false
    }

    private static let directionThreshold: CGFloat = 1.5
    private var lockedSegment: LockedSegment?
    private var lastRawPoint: CGPoint?

    mutating func setShift(_ isHeld: Bool, lastPoint: CGPoint?) {
        if !isHeld {
            lockedSegment = nil
        } else if lockedSegment == nil, let lastPoint {
            // The pointer may be off-axis after a previous locked segment.
            // Measure the new motion from the pointer while continuing the ink from its endpoint.
            lockedSegment = LockedSegment(anchor: lastPoint, pointerOrigin: lastRawPoint ?? lastPoint)
        }
    }

    mutating func append(_ point: CGPoint, shift: Bool, bounds: CGRect? = nil, to points: inout [CGPoint]) {
        setShift(shift, lastPoint: points.last)
        let previousRaw = lastRawPoint ?? points.last
        lastRawPoint = point
        // A modifier change or mouse-up can arrive without any pointer motion.
        guard point != previousRaw else { return }

        guard var segment = lockedSegment else {
            if points.last != point { points.append(point) }
            return
        }

        let dx = point.x - segment.pointerOrigin.x
        let dy = point.y - segment.pointerOrigin.y
        if segment.axis == nil {
            guard max(abs(dx), abs(dy)) >= Self.directionThreshold else { return }
            segment.axis = abs(dx) >= abs(dy) ? .horizontal : .vertical
        }

        var endpoint = segment.axis == .horizontal
            ? CGPoint(x: segment.anchor.x + dx, y: segment.anchor.y)
            : CGPoint(x: segment.anchor.x, y: segment.anchor.y + dy)
        if let bounds {
            endpoint.x = min(bounds.maxX, max(bounds.minX, endpoint.x))
            endpoint.y = min(bounds.maxY, max(bounds.minY, endpoint.y))
        }
        if segment.hasEndpoint {
            // Keep only the current endpoint, even when a user drags back toward the anchor.
            points[points.count - 1] = endpoint
        } else {
            points.append(endpoint)
            segment.hasEndpoint = true
        }
        lockedSegment = segment
    }
}
