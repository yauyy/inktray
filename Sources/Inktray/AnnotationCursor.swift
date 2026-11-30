import AppKit

@MainActor struct AnnotationCursor {
    private var lastPlacement: (id: UUID, location: CGPoint)?
    private static var cachedBadge: (text: String, color: NSColor, layout: NumberCursorLayout, showsPoint: Bool, cursor: NSCursor)?

    mutating func didPlace(_ mark: ImageMark, at point: CGPoint) {
        if mark.tool == .number { lastPlacement = (mark.id, point) }
    }

    mutating func moved(to point: CGPoint) {
        if let lastPlacement, lastPlacement.location != point { self.lastPlacement = nil }
    }

    func cursor(document: ImageDocument, pending: ImageMark?) -> NSCursor {
        switch document.tool {
        case .select: return .arrow
        case .text: return .iBeam
        case .number:
            let pressing = pending.flatMap { $0.tool == .number ? $0 : nil }
            let placed = document.marks.last.flatMap { $0.id == lastPlacement?.id ? $0 : nil }
            let text = pressing?.text ?? String(document.nextNumber)
            let nextRadius = ImageRenderer.numberBadgeWidth(diameter: document.numberDiameter, digitCount: text.count) / 2
            let placedRadius = placed.map { ImageRenderer.numberBounds($0).width / (2 * $0.widthScale) } ?? 0
            return Self.badge(text: text, color: pressing?.color ?? document.color,
                              clearance: max(nextRadius, placedRadius), showsPoint: pressing == nil && placed == nil)
        case .mosaic:
            if document.obscureShape == .rectangle { return .crosshair }
            let diameter = min(96, max(10, document.brushSize))
            let size = CGSize(width: diameter+6, height: diameter+6)
            let image = NSImage(size: size, flipped: false) { rect in
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3))
                NSColor.white.setStroke(); circle.lineWidth = 3; circle.stroke()
                NSColor.black.withAlphaComponent(0.85).setStroke(); circle.lineWidth = 1; circle.stroke()
                return true
            }
            return NSCursor(image: image, hotSpot: CGPoint(x: size.width/2, y: size.height/2))
        default: return .crosshair
        }
    }
    private static func badge(text: String, color: NSColor, clearance: CGFloat, showsPoint: Bool) -> NSCursor {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(location) }
        let layout = NumberCursorLayout(clearance: clearance, location: location, screen: screen?.frame)
        if let cachedBadge, cachedBadge.text == text, cachedBadge.color == color,
           cachedBadge.layout == layout, cachedBadge.showsPoint == showsPoint {
            return cachedBadge.cursor
        }
        let image = NSImage(size: layout.size, flipped: true) { _ in
            let circle = NSBezierPath(ovalIn: layout.badge)
            color.withAlphaComponent(0.9).setFill(); circle.fill()
            NSColor.white.setStroke(); circle.lineWidth = 1; circle.stroke()
            let rgb = color.usingColorSpace(.sRGB) ?? .systemRed
            let foreground: NSColor = rgb.redComponent*0.2126+rgb.greenComponent*0.7152+rgb.blueComponent*0.0722 > 0.78 ? .black : .white
            let diameter = layout.badge.width
            let fontSize = min(diameter*0.53, diameter*1.05/CGFloat(max(1,text.count)))
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: foreground]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: CGPoint(x: layout.badge.midX-size.width/2, y: layout.badge.midY-size.height/2), withAttributes: attributes)
            if showsPoint {
                let point = NSBezierPath(ovalIn: CGRect(x: layout.hotSpot.x - 2, y: layout.hotSpot.y - 2, width: 4, height: 4))
                NSColor.black.setFill(); point.fill()
                NSColor.white.setStroke(); point.lineWidth = 1; point.stroke()
            }
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: layout.hotSpot)
        cachedBadge = (text, color, layout, showsPoint, cursor)
        return cursor
    }
}

struct NumberCursorLayout: Equatable {
    let size: CGSize
    let hotSpot: CGPoint
    let badge: CGRect

    init(clearance: CGFloat, location: CGPoint, screen: CGRect?) {
        let radius: CGFloat = 11
        let pad: CGFloat = 5
        // Leave a gap between the cursor badge and the entire circle on the canvas.
        let offset = ceil((clearance + radius + 4) / sqrt(2))
        let reach = offset + radius + 1
        let left = screen.map { $0.maxX - location.x < reach && location.x - $0.minX > $0.maxX - location.x } ?? false
        let up = screen.map { location.y - $0.minY < reach && $0.maxY - location.y > location.y - $0.minY } ?? false
        let side = pad + reach
        size = CGSize(width: side, height: side)
        hotSpot = CGPoint(x: left ? side - pad : pad, y: up ? side - pad : pad)
        badge = CGRect(x: hotSpot.x + (left ? -offset : offset) - radius,
                       y: hotSpot.y + (up ? -offset : offset) - radius,
                       width: radius * 2, height: radius * 2)
    }
}
