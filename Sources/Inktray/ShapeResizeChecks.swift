import CoreGraphics
import Foundation

enum ShapeResizeChecks {
    static func run() throws -> [String: Any] {
        let shape = CGRect(x: 40, y: 30, width: 80, height: 40)
        let canvas = CGRect(x: 0, y: 0, width: 200, height: 150)
        typealias Handle = ShapeResizeGeometry.Handle
        let grips: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: 40, y: 30)), (.top, CGPoint(x: 80, y: 30)),
            (.topRight, CGPoint(x: 120, y: 30)), (.right, CGPoint(x: 120, y: 50)),
            (.bottomRight, CGPoint(x: 120, y: 70)), (.bottom, CGPoint(x: 80, y: 70)),
            (.bottomLeft, CGPoint(x: 40, y: 70)), (.left, CGPoint(x: 40, y: 50))
        ]
        for (handle, center) in grips {
            try require(ShapeResizeGeometry.handle(at: center, in: shape) == handle,
                        "Wrong handle at \(center)")
        }
        try require(ShapeResizeGeometry.handle(at: CGPoint(x: 62, y: 28), in: shape) == .top &&
                    ShapeResizeGeometry.handle(at: CGPoint(x: 62, y: 50), in: shape) == nil,
                    "The edge strip and shape interior should have distinct hit regions")
        try require(ShapeResizeGeometry.cursorRegions(in: shape).count == 12,
                    "The eight grips and four edge strips should have native cursor regions")

        func resize(_ handle: Handle, _ dx: CGFloat, _ dy: CGFloat, shift: Bool = false) -> CGRect {
            ShapeResizeGeometry.resizedRect(
                from: shape, handle: handle, delta: CGSize(width: dx, height: dy), constrainedTo: canvas,
                preservingAspectRatio: shift
            )
        }
        try require(resize(.topLeft, -16, 12) == CGRect(x: 24, y: 42, width: 96, height: 28),
                    "Free corner drag should retain the opposite corner")
        try require(resize(.right, 15, 30) == CGRect(x: 40, y: 30, width: 95, height: 40),
                    "Free edge drag should change one axis")
        try require(resize(.bottomLeft, 400, -300) == CGRect(x: 116, y: 30, width: 4, height: 4),
                    "Dragging through the anchor should stop at the minimum rather than flipping the shape")
        try require(resize(.bottomRight, 200, 300) == CGRect(x: 40, y: 30, width: 160, height: 120),
                    "Free axes should stop independently at canvas bounds")
        try require(resize(.topLeft, 0, 0, shift: true) == shape,
                    "Grabbing a handle without pointer movement should leave the shape intact")

        let lockedCorner = resize(.bottomRight, 50, 13, shift: true)
        try require(lockedCorner.origin == shape.origin && lockedCorner.width > shape.width &&
                    abs(lockedCorner.width / lockedCorner.height - 2) < 0.000001,
                    "Shift corner drag should preserve the opposite corner and aspect ratio")
        try require(resize(.left, -40, 32, shift: true) == CGRect(x: 0, y: 20, width: 120, height: 60),
                    "Shift edge drag should preserve the opposite edge midpoint and ignore perpendicular pointer movement")
        try require(resize(.bottomRight, 90, 90, shift: true) == CGRect(x: 40, y: 30, width: 160, height: 80),
                    "The tighter canvas bound should constrain both axes during Shift resize")
        let freeRight = resize(.right, 30, 0)
        let lockedRight = resize(.right, 30, 0, shift: true)
        try require(freeRight.height == shape.height && abs(freeRight.width - lockedRight.width) < 0.000001 &&
                    lockedRight.height > shape.height,
                    "Changing Shift reuses the active-axis pointer delta and adjusts the companion axis")

        return ["shapeHandleHitRegions": "passed", "freeShapeResizeBoundaries": "passed",
                "shiftCornerAndEdgeAspectAnchors": "passed"]
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "self-check.shape-resize", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
