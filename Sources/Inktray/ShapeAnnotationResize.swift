import AppKit

extension MarkTool {
    var isResizableShape: Bool { self == .rectangle || self == .ellipse }
}

/// The resize is a canvas preview until mouse-up, when the caller records one undo step.
@MainActor struct ShapeAnnotationResize {
    private struct Drag {
        let original: ImageMark
        let originalRect: CGRect
        let handle: ShapeResizeGeometry.Handle
        let start: CGPoint
        let bounds: CGRect
        let viewToAsset: CGAffineTransform
        let revision: Int
        var pointer: CGPoint
        var draft: ImageMark
    }

    private var drag: Drag?
    var isResizing: Bool { drag != nil }
    var activeHandle: ShapeResizeGeometry.Handle? { drag?.handle }

    func draft(in document: ImageDocument) -> ImageMark? {
        guard let drag, document.revision == drag.revision, document.tool.isResizableShape else { return nil }
        return drag.draft
    }

    func handlesRect(in document: ImageDocument, assetToView: CGAffineTransform, bounds: CGRect) -> CGRect? {
        guard document.tool.isResizableShape,
              let mark = draft(in: document) ?? document.marks.last,
              mark.tool.isResizableShape else { return nil }
        let rect = mark.rect.applying(assetToView)
        guard !rect.isEmpty, bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect) else { return nil }
        return rect
    }

    mutating func begin(at point: CGPoint, in document: ImageDocument, assetToView: CGAffineTransform, bounds: CGRect) -> Bool {
        guard drag == nil, let mark = document.marks.last,
              let rect = handlesRect(in: document, assetToView: assetToView, bounds: bounds),
              let handle = ShapeResizeGeometry.handle(at: point, in: rect) else { return false }
        document.endLiveAdjustment()
        drag = Drag(original: mark, originalRect: rect, handle: handle, start: point,
                    bounds: bounds, viewToAsset: assetToView.inverted(), revision: document.revision,
                    pointer: point, draft: mark)
        return true
    }

    mutating func update(at point: CGPoint, shift: Bool) {
        guard var drag else { return }
        drag.pointer = point
        let delta = CGSize(width: point.x - drag.start.x, height: point.y - drag.start.y)
        let rect = ShapeResizeGeometry.resizedRect(from: drag.originalRect, handle: drag.handle, delta: delta,
                                                   constrainedTo: drag.bounds, preservingAspectRatio: shift)
        if rect == drag.originalRect {
            drag.draft = drag.original
        } else {
            let pixels = rect.applying(drag.viewToAsset)
            drag.draft.points = [pixels.origin, CGPoint(x: pixels.maxX, y: pixels.maxY)]
        }
        self.drag = drag
    }

    mutating func updateShift(_ shift: Bool) {
        guard let point = drag?.pointer else { return }
        update(at: point, shift: shift)
    }

    mutating func finish(in document: ImageDocument) -> ImageMark? {
        defer { cancel() }
        guard let drag, let draft = draft(in: document), draft.points != drag.original.points else { return nil }
        return draft
    }

    mutating func cancel() { drag = nil }
}
