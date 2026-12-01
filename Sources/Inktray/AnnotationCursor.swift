import AppKit

@MainActor struct AnnotationCursor {
    private var lastPlacement: (id: UUID, location: CGPoint)?
    static let hiddenNumber = NSCursor(image: NSImage(size: CGSize(width: 1, height: 1), flipped: false) { _ in true }, hotSpot: .zero)
    private static var cachedBadge: (text: String, color: NSColor, diameter: CGFloat, cursor: NSCursor)?
    private static var cachedBrush: (diameter: CGFloat, cursor: NSCursor)?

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
            let atLastPlacement = lastPlacement.map { $0.id == document.marks.last?.id } ?? false
            // The canvas already shows the number during the press and at the last placement.
            if pending?.tool == .number || atLastPlacement { return Self.hiddenNumber }
            let range = AnnotationDefaults.numberDiameterRange
            let diameter = min(range.upperBound, max(range.lowerBound, document.numberDiameter))
            return Self.badge(text: String(document.nextNumber), color: document.color, diameter: diameter)
        case .mosaic:
            guard document.usesObscureBrush else { return .crosshair }
            let range = AnnotationDefaults.brushSizeRange
            let diameter = min(range.upperBound, max(range.lowerBound, document.brushSize))
            if let cachedBrush = Self.cachedBrush, cachedBrush.diameter == diameter { return cachedBrush.cursor }
            let size = CGSize(width: diameter+6, height: diameter+6)
            let image = NSImage(size: size, flipped: false) { rect in
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3))
                NSColor.white.setStroke(); circle.lineWidth = 3; circle.stroke()
                NSColor.black.withAlphaComponent(0.85).setStroke(); circle.lineWidth = 1; circle.stroke()
                return true
            }
            let cursor = NSCursor(image: image, hotSpot: CGPoint(x: size.width/2, y: size.height/2))
            Self.cachedBrush = (diameter, cursor)
            return cursor
        default: return .crosshair
        }
    }
    private static func badge(text: String, color: NSColor, diameter: CGFloat) -> NSCursor {
        if let cachedBadge, cachedBadge.text == text, cachedBadge.color == color, cachedBadge.diameter == diameter {
            return cachedBadge.cursor
        }
        let width = ImageRenderer.numberBadgeWidth(diameter: diameter, digitCount: text.count)
        let size = CGSize(width: width + 4, height: width + 4)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let image = NSImage(size: size, flipped: true) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            color.withAlphaComponent(0.9).setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 1
            circle.stroke()
            let rgb = color.usingColorSpace(.sRGB) ?? .systemRed
            let foreground: NSColor = rgb.redComponent*0.2126+rgb.greenComponent*0.7152+rgb.blueComponent*0.0722 > 0.78 ? .black : .white
            let fontSize = min(diameter*0.53, width*1.05/CGFloat(max(1,text.count)))
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: foreground]
            let textSize = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2), withAttributes: attributes)
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: center)
        cachedBadge = (text, color, diameter, cursor)
        return cursor
    }
}
