import Foundation

enum PenStrokeConstraintChecks {
    static func run() throws -> [String: String] {
        let origin = CGPoint.zero
        var points = [origin, origin]
        var stroke = PenStrokeConstraint()
        stroke.append(CGPoint(x: 0.5, y: 0.8), shift: true, to: &points)
        try require(points == [origin, origin], "Shift chose an axis for a subpixel-sized movement")

        stroke.append(CGPoint(x: 9, y: 4), shift: true, to: &points)
        stroke.append(CGPoint(x: 4, y: 17), shift: true, to: &points)
        try require(points == [origin, origin, CGPoint(x: 4, y: 0)],
                    "A locked horizontal segment flipped axes or kept a backtracking endpoint")

        stroke.setShift(false, lastPoint: points.last)
        stroke.append(CGPoint(x: 4, y: 17), shift: false, to: &points)
        try require(points == [origin, origin, CGPoint(x: 4, y: 0)],
                    "Releasing Shift without moving added an unwanted segment")

        stroke.append(CGPoint(x: 8, y: 14), shift: false, to: &points)
        let priorSegment = [origin, origin, CGPoint(x: 4, y: 0), CGPoint(x: 8, y: 14)]
        try require(points == priorSegment, "Freehand did not continue from the locked endpoint")

        stroke.append(CGPoint(x: 9, y: 26), shift: true, to: &points)
        stroke.append(CGPoint(x: 30, y: 38), shift: true, to: &points)
        let verticalSegment = priorSegment + [CGPoint(x: 8, y: 38)]
        try require(points == verticalSegment, "Mid-stroke Shift did not keep the vertical axis and settled prefix")

        stroke.setShift(false, lastPoint: points.last)
        stroke.setShift(true, lastPoint: points.last)
        stroke.append(CGPoint(x: 36, y: 39), shift: true, to: &points)
        try require(points == verticalSegment + [CGPoint(x: 14, y: 38)],
                    "Re-pressing Shift without moving did not acquire a new axis from the last endpoint")

        stroke.append(CGPoint(x: 0, y: 39), shift: true,
                      bounds: CGRect(x: 0, y: 0, width: 46, height: 48), to: &points)
        try require(points == verticalSegment + [CGPoint(x: 0, y: 38)],
                    "A re-anchored horizontal segment could leave the canvas")
        return [
            "penHorizontalAndVerticalShiftLock": "passed",
            "penShiftReleaseAndRepress": "passed",
            "penLockedEndpointBacktracking": "passed",
            "penLockedEndpointStaysWithinCanvas": "passed",
        ]
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else {
            throw NSError(domain: "PenStrokeConstraintChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
