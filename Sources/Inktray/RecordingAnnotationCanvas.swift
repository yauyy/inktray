import AppKit

/// Input and display over the live capture area. The encoder receives only
/// the mark layers, without the input surface, cursor chrome or editors.
@MainActor final class RecordingAnnotationCanvas: NSView {
    let document: ImageDocument
    var onAnnotations: ((RecordingAnnotationSnapshot) -> Void)?
    var onRenderFailure: ((Error) -> Void)?

    private var outputSize: CGSize = .zero
    private var isInteractive = false
    private var numberToolIsActive = false
    private var current: ImageMark?
    private var penStroke = PenStrokeConstraint()
    private var shapeResize = ShapeAnnotationResize()
    private var toolCursor = AnnotationCursor()
    private var tracking: NSTrackingArea?
    private var cursorTracking: NSTrackingArea?
    private var numberPreview: MediaCapturePanel?
    private var ownsHiddenCursor = false
    private var documentRevision = -1
    private var editingID: UUID?
    private var committed: [RecordingAnnotationLayer] = []
    private var lastCommittedLayerID: UUID?
    private var displayed: [RecordingAnnotationLayer] = []
    private var preview: RecordingAnnotationPreview?
    private var revision = 0
    private lazy var textEditor = AnnotationTextEditor(host: self, document: document)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    init(document: ImageDocument) {
        self.document = document
        super.init(frame: .zero)
        setAccessibilityLabel("录制标注画布")
        document.onMutation = { [weak self] in self?.publishMarks() }
        textEditor.onChange = { [weak self] in self?.publishMarks() }
        textEditor.onDraftChange = { [weak self] in self?.publishMarks() }
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Prepare both the click-through overlay and the encoder's first frame.
    /// Throw synchronously so capture never starts with a missing layer.
    func configure(outputSize: CGSize) throws -> RecordingAnnotationSnapshot {
        guard outputSize.width.isFinite, outputSize.height.isFinite,
              outputSize.width > 0, outputSize.height > 0 else { throw RecordingFailure("录制标注尺寸无效。") }
        if self.outputSize != outputSize {
            self.outputSize = outputSize
            documentRevision = -1
        }
        preview = nil
        return try makeSnapshot()
    }

    func updateInteraction(isRecording: Bool) {
        if document.tool != .text { textEditor.commit() }
        let interactive = isRecording && document.tool != .select
        if interactive != isInteractive {
            isInteractive = interactive
            window?.ignoresMouseEvents = !interactive
        }
        if !interactive || !document.tool.isResizableShape { cancelShapeResize() }
        let wasShowingNumberCursor = numberToolIsActive
        let showsNumberCursor = isInteractive && document.tool == .number
        // A nonactivating panel needs to own the cursor before the first click.
        if showsNumberCursor && !wasShowingNumberCursor { window?.makeKey() }
        numberToolIsActive = showsNumberCursor
        if showsNumberCursor != wasShowingNumberCursor || !showsNumberCursor { window?.invalidateCursorRects(for: self) }
        updateNumberPreview()
        needsDisplay = true
    }

    func commitText() { textEditor.commit() }

    func clearAnnotations() {
        textEditor.commit()
        let hadDraft = current != nil || shapeResize.isResizing
        current = nil
        shapeResize.cancel()
        let revision = document.revision
        document.clearRecordingMarks()
        if hadDraft && revision == document.revision { publishMarks() }
        window?.invalidateCursorRects(for: self)
        updateNumberPreview()
    }

    func escape() -> Bool {
        if textEditor.isEditing { textEditor.cancel(); return true }
        if cancelShapeResize() { return true }
        if current != nil {
            current = nil
            window?.invalidateCursorRects(for: self)
            publishMarks()
            updateNumberPreview()
            return true
        }
        guard document.tool != .select else { return false }
        document.tool = .select
        return true
    }

    func showEffects(_ preview: RecordingAnnotationPreview) {
        guard preview.revision == revision else { return }
        self.preview = preview
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        if let cursorTracking { removeTrackingArea(cursorTracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        let cursorArea = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .cursorUpdate, .inVisibleRect], owner: self)
        addTrackingArea(area)
        addTrackingArea(cursorArea)
        tracking = area
        cursorTracking = cursorArea
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        if isInteractive {
            addCursorRect(bounds, cursor: numberToolIsActive ? AnnotationCursor.hiddenNumber : toolCursor.cursor(document: document, pending: current))
            if let rect = shapeHandlesRect {
                for region in ShapeResizeGeometry.cursorRegions(in: rect) {
                    let area = region.rect.intersection(bounds)
                    if !area.isEmpty { addCursorRect(area, cursor: region.handle.cursor) }
                }
            }
        }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        toolCursor.moved(to: convert(event.locationInWindow, from: nil))
        hideNumberPreview()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            hideNumberPreview()
            if let numberPreview {
                window?.removeChildWindow(numberPreview)
                numberPreview.close()
                self.numberPreview = nil
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        if numberToolIsActive, bounds.contains(convert(event.locationInWindow, from: nil)) {
            updateNumberPreview()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        toolCursor.moved(to: point)
        updateNumberPreview()
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isInteractive, current == nil, !shapeResize.isResizing, !textEditor.isEditing, bounds.contains(point),
              document.adjustAnnotationSize(with: event) else {
            super.scrollWheel(with: event)
            return
        }
        window?.invalidateCursorRects(for: self)
        if numberToolIsActive { updateNumberPreview() }
        else { toolCursor.cursor(document: document, pending: nil).set() }
    }

    private func updateNumberPreview() {
        let location = NSEvent.mouseLocation
        guard numberToolIsActive, document.tool == .number, let window, window.isVisible,
              NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            hideNumberPreview()
            return
        }
        let cursor = toolCursor.cursor(document: document, pending: current)
        if cursor === AnnotationCursor.hiddenNumber {
            if numberPreview?.isVisible == true { numberPreview?.orderOut(nil) }
        } else {
            let preview = numberPreview ?? makeNumberPreview(for: window)
            let image = cursor.image
            let frame = CGRect(x: location.x - cursor.hotSpot.x, y: location.y + cursor.hotSpot.y - image.size.height,
                               width: image.size.width, height: image.size.height)
            let imageView = preview.contentView as? NSImageView
            if imageView?.image !== image { imageView?.image = image }
            if preview.frame != frame { preview.setFrame(frame, display: true) }
            if !preview.isVisible { preview.orderFrontRegardless() }
        }
        // The panel is UI-only. AppKit can reset a nonactivating window's
        // native cursor after mouse-up even while the pointer stays in it.
        AnnotationCursor.hiddenNumber.set()
        NSCursor.setHiddenUntilMouseMoves(true)
        ownsHiddenCursor = true
    }

    private func makeNumberPreview(for parent: NSWindow) -> MediaCapturePanel {
        let panel = MediaCapturePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: parent.level.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let image = NSImageView(frame: .zero)
        image.imageScaling = .scaleNone
        panel.contentView = image
        parent.addChildWindow(panel, ordered: .above)
        numberPreview = panel
        return panel
    }

    private func hideNumberPreview() {
        if numberPreview?.isVisible == true { numberPreview?.orderOut(nil) }
        if ownsHiddenCursor {
            NSCursor.setHiddenUntilMouseMoves(false)
            ownsHiddenCursor = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isInteractive, bounds.contains(point) else { return }
        window?.makeKeyAndOrderFront(nil)
        if document.tool == .text {
            textEditor.begin(at: point, pixelScale: document.size.width / bounds.width, allowedRect: bounds)
        } else {
            textEditor.commit()
            window?.makeFirstResponder(self)
            if current == nil,
               shapeResize.begin(at: point, in: document, assetToView: assetToView, bounds: bounds) {
                if let rect = shapeHandlesRect { ShapeResizeGeometry.handle(at: point, in: rect)?.cursor.set() }
                return
            }
            current = document.makeMark(at: assetPoint(point), pixelScale: document.size.width / bounds.width)
            penStroke = PenStrokeConstraint()
            if current?.tool == .pen {
                penStroke.setShift(event.modifierFlags.contains(.shift), lastPoint: current?.points.last)
            }
            window?.invalidateCursorRects(for: self)
            publishMarks()
            updateNumberPreview()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if shapeResize.isResizing {
            shapeResize.update(at: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
            publishMarks()
            return
        }
        guard current != nil else { return }
        updateStroke(with: event)
        publishMarks()
        updateNumberPreview()
    }

    override func mouseUp(with event: NSEvent) {
        if shapeResize.isResizing {
            shapeResize.update(at: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
            if let resized = shapeResize.finish(in: document) { document.replace(resized) }
            else { publishMarks() }
            window?.invalidateCursorRects(for: self)
            return
        }
        guard current != nil else { return }
        updateStroke(with: event)
        let mark = current
        current = nil
        if let mark, mark.tool == .number || mark.isBrush || mark.rect.width > 1 || mark.rect.height > 1,
           mark.isBrush || (mark.tool != .mosaic && mark.tool != .redact) || !mark.rect.isEmpty {
            let location = convert(event.locationInWindow, from: nil)
            toolCursor.didPlace(mark, at: location)
            document.append(mark)
            if mark.tool == .number {
                updateNumberPreview()
                return
            }
        } else {
            publishMarks()
        }
        window?.invalidateCursorRects(for: self)
    }

    override func flagsChanged(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        if shapeResize.isResizing {
            shapeResize.updateShift(shift)
            publishMarks()
        } else if current?.tool == .pen {
            penStroke.setShift(shift, lastPoint: current?.points.last)
        }
        super.flagsChanged(with: event)
    }

    private func updateStroke(with event: NSEvent) {
        let point = assetPoint(convert(event.locationInWindow, from: nil))
        if current?.tool == .pen {
            penStroke.append(point, shift: event.modifierFlags.contains(.shift),
                             bounds: CGRect(origin: .zero, size: document.size), to: &current!.points)
        } else if current?.isBrush == true {
            if current?.points.last != point { current?.points.append(point) }
        } else {
            current?.points[1] = point
        }
    }

    private func assetPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(document.size.width, max(0, point.x * document.size.width / bounds.width)),
                y: min(document.size.height, max(0, point.y * document.size.height / bounds.height)))
    }

    private var assetToView: CGAffineTransform {
        CGAffineTransform(a: bounds.width / document.size.width, b: 0, c: 0,
                          d: bounds.height / document.size.height, tx: bounds.minX, ty: bounds.minY)
    }

    private var shapeHandlesRect: CGRect? {
        guard isInteractive, current == nil else { return nil }
        return shapeResize.handlesRect(in: document, assetToView: assetToView, bounds: bounds)
    }

    @discardableResult private func cancelShapeResize() -> Bool {
        guard shapeResize.isResizing else { return false }
        shapeResize.cancel()
        window?.invalidateCursorRects(for: self)
        publishMarks()
        return true
    }

    private func publishMarks() {
        guard outputSize.width > 0, outputSize.height > 0 else { return }
        do {
            let snapshot = try makeSnapshot()
            onAnnotations?(snapshot)
        } catch {
            onRenderFailure?(error)
        }
    }

    private func makeSnapshot() throws -> RecordingAnnotationSnapshot {
        if documentRevision != document.revision || editingID != textEditor.editingMarkID {
            let marks = document.marks.filter { $0.id != textEditor.editingMarkID }
            var layers: [RecordingAnnotationLayer] = []
            var lastID: UUID?
            for mark in marks {
                if let layer = try rasterize(mark) {
                    layers.append(layer)
                    lastID = mark.id
                } else if mark.tool == .mosaic || mark.tool == .redact {
                    throw RecordingFailure("无法生成录制遮挡，请重新框选并检查遮挡区域。")
                }
            }
            editingID = textEditor.editingMarkID
            lastCommittedLayerID = lastID
            committed = layers
            documentRevision = document.revision
        }
        var layers = committed
        if let draft = shapeResize.draft(in: document) {
            if lastCommittedLayerID == draft.id { layers.removeLast() }
            if let layer = try rasterize(draft) { layers.append(layer) }
        }
        if let current, let drawing = try rasterize(current) { layers.append(drawing) }
        displayed = layers
        if let draft = textEditor.editingMark, !draft.text.isEmpty, let drawing = try rasterize(draft) {
            layers.append(drawing)
        }
        revision += 1
        needsDisplay = true
        return RecordingAnnotationSnapshot(revision: revision, layers: layers)
    }

    private func rasterize(_ mark: ImageMark) throws -> RecordingAnnotationLayer? {
        try RecordingAnnotationLayer.make(from: mark, base: document.image, outputSize: outputSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard outputSize.width > 0, outputSize.height > 0 else { return }
        // A nearly transparent fill keeps clicks on blank pixels in the
        // annotation window while a drawing tool is selected.
        NSColor.black.withAlphaComponent(isInteractive ? 0.01 : 0).setFill()
        dirtyRect.fill(using: .copy)
        let scale = CGAffineTransform(scaleX: bounds.width / outputSize.width, y: bounds.height / outputSize.height)
        for (index, layer) in displayed.enumerated() {
            // Before the first live frame, use the opaque mask itself for
            // blur/mosaic. Never show stale frozen pixels as a live preview.
            let effect = preview?.revision == revision ? preview?.effects[index] : nil
            let image = NSImage(cgImage: effect ?? layer.image, size: layer.rect.size)
            image.draw(in: layer.rect.applying(scale), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        // Guides are drawn into this window only. The encoder receives mark layers.
        if let rect = shapeHandlesRect { ShapeResizeGeometry.drawHandles(in: rect) }
    }
}
