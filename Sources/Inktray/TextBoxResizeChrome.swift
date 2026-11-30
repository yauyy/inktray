import AppKit

/// Four movable borders and two fixed-size transform controls. Its transparent
/// interior passes clicks to NSTextView, including when rotated or scaled.
@MainActor final class TextBoxResizeChrome: NSView {
    var geometry = TextTransformGeometry(box:.zero) { didSet { updateGrips(); needsDisplay = true } }
    var onBegin: ((TextTransformHandle, CGPoint) -> Void)?
    var onDrag: ((TextTransformHandle, CGPoint, Bool) -> Void)?
    var onEnd: (() -> Void)?
    var onResetRotation: (() -> Void)?
    private let scaleGrip = TextTransformGrip(handle:.scale)
    private let rotationGrip = TextTransformGrip(handle:.rotate)
    private var moving = false
    override var isFlipped: Bool { true }
    override init(frame:NSRect) {
        super.init(frame:frame)
        for grip in [scaleGrip,rotationGrip] {
            grip.onBegin = { [weak self] kind,p in self?.onBegin?(kind,p) }
            grip.onDrag = { [weak self] kind,p,shift in self?.onDrag?(kind,p,shift) }
            grip.onEnd = { [weak self] in self?.onEnd?() }
            grip.onResetRotation = { [weak self] in self?.onResetRotation?() }
            addSubview(grip)
        }
        toolTip = "拖动边框移动文字；右下角整体缩放；顶部旋转"
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? {
        let p = convert(point,from:superview)
        guard bounds.contains(p) else { return nil }
        for grip in [rotationGrip,scaleGrip] where grip.frame.insetBy(dx:-2,dy:-2).contains(p) { return grip }
        return geometry.isBorder(p) ? self : nil
    }
    private func updateGrips() {
        for (grip,p) in [(scaleGrip,geometry.scalePoint),(rotationGrip,geometry.rotationPoint)] {
            grip.frame = CGRect(x:p.x-10,y:p.y-10,width:20,height:20)
            window?.invalidateCursorRects(for:grip)
        }
        window?.invalidateCursorRects(for:self)
    }
    override func resetCursorRects() {
        let points = geometry.corners
        for index in 0..<4 {
            let a = points[index], b = points[(index+1)%4]
            let steps = max(1,Int(hypot(b.x-a.x,b.y-a.y)/5))
            for step in 0...steps {
                let t = CGFloat(step)/CGFloat(steps)
                addCursorRect(CGRect(x:a.x+(b.x-a.x)*t-4,y:a.y+(b.y-a.y)*t-4,width:8,height:8).intersection(bounds),cursor:.openHand)
            }
        }
    }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect:NSRect) {
        guard !geometry.box.isEmpty else { return }
        let points = geometry.corners, path = NSBezierPath()
        path.move(to:points[0]); for p in points.dropFirst() { path.line(to:p) }; path.close()
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke(); path.lineWidth = 1; path.stroke()
        let stem = NSBezierPath(); stem.move(to:geometry.topMiddle); stem.line(to:geometry.rotationPoint); stem.stroke()
    }
    override func mouseDown(with event:NSEvent) {
        moving = true; NSCursor.closedHand.set()
        onBegin?(.move,convert(event.locationInWindow,from:nil))
    }
    override func mouseDragged(with event:NSEvent) {
        guard moving else { return }; onDrag?(.move,convert(event.locationInWindow,from:nil),event.modifierFlags.contains(.shift))
    }
    override func mouseUp(with event:NSEvent) { guard moving else { return }; moving = false; NSCursor.openHand.set(); onEnd?() }
}

@MainActor private final class TextTransformGrip: NSView {
    let handle:TextTransformHandle
    var onBegin: ((TextTransformHandle,CGPoint) -> Void)?
    var onDrag: ((TextTransformHandle,CGPoint,Bool) -> Void)?
    var onEnd: (() -> Void)?
    var onResetRotation: (() -> Void)?
    private var dragging = false
    override var isFlipped:Bool { true }
    init(handle:TextTransformHandle) {
        self.handle = handle; super.init(frame:.zero)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        setAccessibilityLabel(handle == .scale ? "等比例缩放文字" : "旋转文字")
        toolTip = handle == .scale ? "拖动等比例放大或缩小整段文字" : "拖动旋转文字；Shift 按 15° 吸附；双击归零"
    }
    required init?(coder:NSCoder) { nil }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:handle == .scale ? .crosshair : .openHand) }
    override func draw(_ dirtyRect:NSRect) {
        let path = handle == .rotate ? NSBezierPath(ovalIn:bounds.insetBy(dx:0.5,dy:0.5)) : NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:4,yRadius:4)
        NSColor.white.setFill(); path.fill(); NSColor.controlAccentColor.setStroke(); path.lineWidth = 1; path.stroke()
        let image = InterfaceIcons.image(symbol:handle == .scale ? "arrow.up.left.and.arrow.down.right" : "arrow.clockwise",size:13)
        image.draw(in:bounds.insetBy(dx:3.5,dy:3.5),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    }
    override func mouseDown(with event:NSEvent) {
        if handle == .rotate && event.clickCount == 2 { onResetRotation?(); return }
        dragging = true; onBegin?(handle,superview?.convert(event.locationInWindow,from:nil) ?? .zero)
    }
    override func mouseDragged(with event:NSEvent) {
        guard dragging else { return }
        onDrag?(handle,superview?.convert(event.locationInWindow,from:nil) ?? .zero,event.modifierFlags.contains(.shift))
    }
    override func mouseUp(with event:NSEvent) { guard dragging else { return }; dragging = false; onEnd?() }
}
