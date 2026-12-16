import AppKit

/// A drag edits a preview at the original z-index. Only mouse-up mutates the
/// document, so Undo restores one whole gesture and later masks stay on top.
@MainActor final class AnnotationSelection: NSObject {
    private enum Operation { case move, resize(ShapeResizeGeometry.Handle), endpoint(Int) }
    private struct Drag {
        let initial: ImageMark
        let operation: Operation
        let origin: CGPoint
        let frame: CGRect
        let bounds: CGRect
        let revision: Int
    }
    private var drag: Drag?
    private(set) var draft: ImageMark?
    private var id: UUID?
    private weak var document: ImageDocument?
    private var selected: ImageMark? {
        guard let document, document.tool == .select, let id else { return nil }
        return document.marks.first { $0.id == id }
    }
    var isSelected: Bool { selected != nil }
    var isDragging: Bool { drag != nil }

    func clear() { id = nil; drag = nil; draft = nil }
    func validate() {
        if !isSelected || (drag != nil && drag?.revision != document?.revision) { clear() }
    }

    private func frame(_ mark: ImageMark) -> CGRect {
        switch mark.tool {
        case .number: return ImageRenderer.numberBounds(mark)
        case .text: return ImageRenderer.textVisualBounds(mark)
        case .pen: return ImageRenderer.paintedBounds(mark)
        case .mosaic: return mark.isBrush ? ImageRenderer.paintedBounds(mark) : mark.rect
        default: return mark.rect
        }
    }

    private func hit(_ mark: ImageMark, at p: CGPoint, tolerance: CGFloat) -> Bool {
        guard ImageRenderer.paintedBounds(mark).insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return false }
        let path = CGMutablePath()
        switch mark.tool {
        case .text: return ImageRenderer.textHitTest(mark, point: p, tolerance: tolerance)
        case .number: return ImageRenderer.numberBounds(mark).insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .mosaic: return ImageRenderer.obscurePath(mark)?.contains(p) == true
        case .redact: return mark.rect.contains(p)
        case .rectangle: path.addRect(mark.rect)
        case .ellipse: path.addEllipse(in: mark.rect)
        case .pen, .arrow:
            path.addLines(between: mark.points)
            if mark.tool == .arrow, let a = mark.points.first, let b = mark.points.last {
                let direction = atan2(b.y-a.y, b.x-a.x), length = max(18, mark.width * 4)
                for angle in [direction - 0.5, direction + 0.5] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x - length*cos(angle), y: b.y - length*sin(angle)))
                }
            }
        default: return false
        }
        return path.copy(strokingWithWidth: mark.width + 2*tolerance, lineCap: .round,
                         lineJoin: .round, miterLimit: 2).contains(p)
    }

    private func grip(at p: CGPoint, transform: CGAffineTransform) -> Operation? {
        guard let mark = selected else { return nil }
        if mark.tool == .arrow {
            for (i, point) in mark.points.enumerated() {
                let v = point.applying(transform)
                if hypot(p.x-v.x, p.y-v.y) <= 7 { return .endpoint(i) }
            }
            return nil
        }
        let box = frame(mark).applying(transform)
        if let handle = ShapeResizeGeometry.grip(at: p, in: box) { return .resize(handle) }
        return nil
    }

    func cursor(at point: CGPoint, transform: CGAffineTransform) -> NSCursor? {
        if let grip = grip(at: point, transform: transform) {
            if case .resize(let handle) = grip { return handle.cursor }
            return .crosshair
        }
        guard let mark = selected, frame(mark).applying(transform).contains(point) else { return nil }
        return .openHand
    }

    @discardableResult func begin(at point: CGPoint, in doc: ImageDocument, transform: CGAffineTransform,
                                  bounds: CGRect, allowGrip: Bool = true) -> Bool {
        guard doc.tool == .select, bounds.contains(point), transform.a > 0, transform.d > 0 else { clear(); return false }
        if document !== doc { clear(); document = doc }
        let inverse = transform.inverted()
        let p = point.applying(inverse)
        let operation: Operation
        let mark: ImageMark
        if allowGrip, let handle = grip(at: point, transform: transform), let current = selected {
            operation = handle; mark = current
        } else if let candidate = doc.marks.reversed().first(where: { hit($0, at: p, tolerance: 4 * inverse.a) }) {
            operation = .move; mark = candidate
        } else if let current = selected, frame(current).contains(p) {
            operation = .move; mark = current
        } else { clear(); return false }
        doc.endLiveAdjustment()
        id = mark.id
        draft = nil
        drag = Drag(initial: mark, operation: operation, origin: p, frame: frame(mark),
                    bounds: bounds.applying(inverse), revision: doc.revision)
        return true
    }

    private func moved(_ mark: ImageMark, by delta: CGPoint, in bounds: CGRect) -> ImageMark {
        let box = frame(mark)
        let dx = max(min(0, bounds.minX - box.minX), min(max(0, bounds.maxX - box.maxX), delta.x))
        let dy = max(min(0, bounds.minY - box.minY), min(max(0, bounds.maxY - box.maxY), delta.y))
        return mark.translated(by: CGPoint(x: dx, y: dy))
    }

    func update(at point: CGPoint, transform: CGAffineTransform, shift: Bool) {
        guard let drag, document?.revision == drag.revision, isSelected else { clear(); return }
        let p = point.applying(transform.inverted())
        let delta = CGPoint(x: p.x - drag.origin.x, y: p.y - drag.origin.y)
        var mark = drag.initial
        switch drag.operation {
        case .move: mark = moved(mark, by: delta, in: drag.bounds)
        case .endpoint(let i):
            let start = mark.points[i]
            mark.points[i] = CGPoint(x: min(drag.bounds.maxX, max(drag.bounds.minX, start.x + delta.x)),
                                     y: min(drag.bounds.maxY, max(drag.bounds.minY, start.y + delta.y)))
        case .resize(let handle):
            let f = drag.frame
            guard f.width > 0, f.height > 0 else { return }
            let uniform = mark.tool == .number || mark.tool == .text || mark.isBrush
            let r = ShapeResizeGeometry.resizedRect(from: f, handle: handle, delta: CGSize(width: delta.x, height: delta.y),
                                                     constrainedTo: drag.bounds, preservingAspectRatio: shift || uniform)
            let ratio = r.width / f.width
            if mark.tool == .text || mark.tool == .number {
                mark = mark.translated(by: CGPoint(x: r.midX - f.midX, y: r.midY - f.midY))
                if mark.tool == .text { mark.textScale *= ratio }
                else { mark.numberDiameter = (mark.numberDiameter ?? max(26, mark.width*7)) * ratio }
            } else {
                mark.points = mark.points.map { CGPoint(x: r.minX + ($0.x-f.minX)*ratio,
                                                        y: r.minY + ($0.y-f.minY)*r.height/f.height) }
                if mark.isBrush { mark.width *= ratio }
            }
        }
        let original = drag.initial
        draft = mark.points == original.points && mark.numberDiameter == original.numberDiameter &&
            mark.textScale == original.textScale && mark.width == original.width ? nil : mark
    }

    func finish() {
        let final = draft, revision = drag?.revision
        drag = nil; draft = nil
        if let final, document?.revision == revision, isSelected { document?.replace(final) }
    }

    func draw(transform: CGAffineTransform) {
        guard let mark = draft ?? selected else { return }
        if mark.tool == .arrow {
            for point in mark.points {
                let v = point.applying(transform)
                let handle = NSBezierPath(ovalIn: CGRect(x: v.x-4, y: v.y-4, width: 8, height: 8))
                NSColor.windowBackgroundColor.setFill(); handle.fill()
                NSColor.controlAccentColor.setStroke(); handle.lineWidth = 1.5; handle.stroke()
            }
        } else {
            ShapeResizeGeometry.drawHandles(in: frame(mark).applying(transform))
        }
    }

    func handle(_ event: NSEvent, transform: CGAffineTransform, bounds: CGRect) -> Bool {
        guard let mark = selected, let document, !isDragging else { return false }
        if event.keyCode == 51 || event.keyCode == 117 { remove(); return true }
        guard let delta = CaptureCoordinator.nudgeOffset(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return false }
        let moved = moved(mark, by: CGPoint(x: delta.x/transform.a, y: delta.y/transform.d),
                          in: bounds.applying(transform.inverted()))
        if moved.points != mark.points { document.replace(moved) }
        return true
    }

    func menu(at point: CGPoint, in doc: ImageDocument, transform: CGAffineTransform, bounds: CGRect) -> NSMenu? {
        guard begin(at: point, in: doc, transform: transform, bounds: bounds, allowGrip: false),
              let mark = selected else { return nil }
        drag = nil
        let menu = NSMenu()
        if mark.tool != .redact && (mark.tool != .mosaic || mark.obscureStyle == .solid) {
            let colors: [(String,NSColor)] = [("红色",.systemRed), ("橙色",.systemOrange), ("黄色",.systemYellow),
                ("绿色",.systemGreen), ("蓝色",.systemBlue), ("紫色",.systemPurple), ("白色",.white), ("黑色",.black)]
            let palette = NSMenu()
            for (name,color) in colors {
                let item = palette.addItem(withTitle: name, action: #selector(recolor(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = color
                item.state = color == mark.color ? .on : .off
                item.image = NSImage(size: CGSize(width: 14, height: 14), flipped: false) { rect in
                    color.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill(); return true
                }
            }
            menu.addItem(withTitle: "更改颜色", action: nil, keyEquivalent: "").submenu = palette
        }
        menu.addItem(withTitle: "删除标注", action: #selector(remove), keyEquivalent: "\u{8}").target = self
        return menu
    }

    @objc func recolor(_ item: NSMenuItem) {
        guard var mark = selected, let color = item.representedObject as? NSColor, mark.color != color else { return }
        mark.color = color.withAlphaComponent(1)
        document?.replace(mark)
    }
    @objc private func remove() {
        guard let mark = selected else { return }
        clear(); document?.remove(id: mark.id)
    }
}
