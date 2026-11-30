import CoreGraphics

/// Text uses an intrinsic, unscaled box in flipped coordinates. Rotation and
/// uniform scale are applied around its center; its dimensions never stretch.
enum TextTransformHandle { case move, scale, rotate }

struct TextTransformGeometry {
    var box: CGRect
    var scale: CGFloat = 1
    var angle: CGFloat = 0
    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    var radians: CGFloat { angle * .pi / 180 }
    func point(_ local: CGPoint) -> CGPoint {
        let x = (local.x-box.midX)*scale, y = (local.y-box.midY)*scale
        return CGPoint(x: center.x+cos(radians)*x-sin(radians)*y,
                       y: center.y+sin(radians)*x+cos(radians)*y)
    }
    func inverse(_ world: CGPoint) -> CGPoint {
        let x = world.x-center.x, y = world.y-center.y, s = max(0.01,scale)
        return CGPoint(x: center.x+(cos(radians)*x+sin(radians)*y)/s,
                       y: center.y+(-sin(radians)*x+cos(radians)*y)/s)
    }
    var corners: [CGPoint] {
        [CGPoint(x:box.minX,y:box.minY),CGPoint(x:box.maxX,y:box.minY),
         CGPoint(x:box.maxX,y:box.maxY),CGPoint(x:box.minX,y:box.maxY)].map(point)
    }
    var visualBounds: CGRect {
        let p = corners
        let x = p.map(\.x), y = p.map(\.y)
        return CGRect(x:x.min()!,y:y.min()!,width:x.max()!-x.min()!,height:y.max()!-y.min()!)
    }
    var scalePoint: CGPoint { corners[2] }
    var topMiddle: CGPoint { point(CGPoint(x:box.midX,y:box.minY)) }
    var rotationPoint: CGPoint {
        let p = topMiddle
        return CGPoint(x:p.x+sin(radians)*26,y:p.y-cos(radians)*26)
    }
    func isBorder(_ p: CGPoint, tolerance:CGFloat = 5) -> Bool {
        let local = inverse(p), distance = tolerance/max(0.01,scale)
        return box.insetBy(dx:-distance,dy:-distance).contains(local) &&
            !box.insetBy(dx:min(distance,box.width/2),dy:min(distance,box.height/2)).contains(local)
    }
    static func normalizedAngle(_ value:CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        let remainder = value.truncatingRemainder(dividingBy:360)
        return remainder > 180 ? remainder-360 : remainder < -180 ? remainder+360 : remainder
    }
    /// Keep the displayed top-left fixed, including after rotation.
    func scaled(to value:CGFloat) -> TextTransformGeometry {
        var next = self; next.scale = min(8,max(0.15,value))
        let anchor = corners[0]
        let x = box.width*next.scale/2, y = box.height*next.scale/2
        let newCenter = CGPoint(x:anchor.x+cos(radians)*x-sin(radians)*y,
                                y:anchor.y+sin(radians)*x+cos(radians)*y)
        next.box.origin = CGPoint(x:newCenter.x-box.width/2,y:newCenter.y-box.height/2)
        return next
    }
    func scaleForDrag(from start:CGPoint,to current:CGPoint) -> CGFloat {
        let anchor = corners[0], x = start.x-anchor.x, y = start.y-anchor.y
        let denominator = x*x+y*y
        guard denominator > 0.001 else { return scale }
        return min(8,max(0.15,scale*((current.x-anchor.x)*x+(current.y-anchor.y)*y)/denominator))
    }
}
