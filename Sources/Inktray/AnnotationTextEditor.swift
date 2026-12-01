import AppKit
import Combine

/// Native NSTextView retains IME, selection and multiline editing inside a
/// transformed parent. Renderer and native controls share the same geometry.
@MainActor final class AnnotationTextEditor: NSObject, NSTextViewDelegate {
    private weak var host:NSView?
    private let document:ImageDocument
    private var editor:InlineAnnotationTextView?
    private var clippingView:AnnotationTextClipView?
    private var transformView:AnnotationTextTransformView?
    private var chrome:TextBoxResizeChrome?
    private var mark:ImageMark?
    private var scale:CGFloat = 1
    private var allowed = CGRect.zero
    private var imageOrigin = CGPoint.zero
    private var gesture:(mark:ImageMark, geometry:TextTransformGeometry, point:CGPoint)?
    private var finishing = false
    private var styleObserver:AnyCancellable?
    var onChange:(() -> Void)?
    var onDraftChange: (() -> Void)?
    var isEditing:Bool { editor != nil }
    var editingFrame:CGRect? { editingGeometry?.visualBounds }
    var editingMark:ImageMark? { mark }
    var editingGeometry:TextTransformGeometry? {
        guard let mark else { return nil }
        let b = ImageRenderer.textBounds(mark)
        return TextTransformGeometry(box:CGRect(x:imageOrigin.x+b.minX/scale,y:imageOrigin.y+b.minY/scale,
                                                width:b.width/scale,height:b.height/scale),
                                     scale:mark.textScale,angle:mark.textRotation)
    }
    var editingMarkID:UUID? { mark.flatMap { m in document.marks.contains { $0.id == m.id } ? m.id : nil } }

    init(host:NSView,document:ImageDocument) {
        self.host = host; self.document = document; super.init()
        styleObserver = Publishers.CombineLatest3(document.$fontSize,document.$color,document.$textBold).dropFirst().sink { [weak self] size,color,bold in
            guard let self,let editor = self.editor,self.mark != nil else { return }
            self.mark?.fontSize = size*self.scale; self.mark?.color = color; self.mark?.textBold = bold
            editor.font = NSFont.systemFont(ofSize:size,weight:bold ? .semibold : .regular)
            editor.textColor = color; editor.insertionPointColor = color; self.resizeEditor()
        }
    }
    func begin(at point:CGPoint,pixelScale:CGFloat,allowedRect:CGRect,imageOrigin:CGPoint = .zero,cornerRadius:CGFloat = 0) {
        commit()
        guard let host,allowedRect.contains(point) else { return }
        scale = max(0.01,pixelScale); allowed = allowedRect; self.imageOrigin = imageOrigin
        let asset = CGPoint(x:(point.x-imageOrigin.x)*scale,y:(point.y-imageOrigin.y)*scale)
        let existing = document.marks.reversed().first { $0.tool == .text && ImageRenderer.textHitTest($0,point:asset,tolerance:4*scale) }
        if let existing {
            document.fontSize = (existing.fontSize ?? max(18,existing.width*5))/scale
            document.color = existing.color; document.textBold = existing.textBold
        }
        var value = existing ?? document.makeMark(at:asset,pixelScale:scale)
        if existing == nil {
            let origin = CGPoint(x:max(allowed.minX,min(point.x,allowed.maxX-min(28,allowed.width))),
                                 y:max(allowed.minY,min(point.y,allowed.maxY-min(28,allowed.height))))
            value.points = [CGPoint(x:(origin.x-imageOrigin.x)*scale,y:(origin.y-imageOrigin.y)*scale)]
        }
        // Old manual widths are only a legacy render format. Editing follows
        // the confirmed content-driven behavior and never exposes resize edges.
        value.textAutoSize = true; value.textBoxWidth = nil; value.textBoxHeight = nil; value.textBoxMaxWidth = nil
        mark = value
        let clip = AnnotationTextClipView(frame:allowed)
        clip.identifier = NSUserInterfaceItemIdentifier("annotation-text-clip")
        clip.wantsLayer = true; clip.layer?.masksToBounds = true
        clip.cornerRadius = max(0,min(cornerRadius,allowed.width/2,allowed.height/2)); clip.layer?.cornerRadius = clip.cornerRadius
        let transformed = AnnotationTextTransformView(frame:.zero)
        let input = InlineAnnotationTextView(frame:.zero)
        input.delegate = self; input.isRichText = false; input.importsGraphics = false; input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false; input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.drawsBackground = true; input.backgroundColor = .white.withAlphaComponent(0.08)
        input.textContainerInset = .zero; input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.widthTracksTextView = true; input.textContainer?.heightTracksTextView = false
        input.isHorizontallyResizable = false; input.isVerticallyResizable = false
        input.font = NSFont.systemFont(ofSize:(value.fontSize ?? max(18,value.width*5))/scale,weight:value.textBold ? .semibold : .regular)
        input.textColor = value.color; input.insertionPointColor = value.color; input.string = value.text
        input.wantsLayer = true
        input.setAccessibilityLabel("原位标注文字")
        input.setAccessibilityHelp("内容自适应；拖动边框移动，右下角整体缩放，顶部旋转；回车换行，Command 加回车完成，Esc 取消。")
        input.onCommit = { [weak self] in self?.commit() }; input.onCancel = { [weak self] in self?.cancel() }
        input.onResign = { [weak self] in if self?.gesture == nil { self?.commit(restoreFocus:false) } }
        input.onAdjustSize = { [weak self] event in
            guard let self, self.gesture == nil, self.document.tool == .text else { return false }
            return self.document.adjustAnnotationSize(with: event)
        }
        let controls = TextBoxResizeChrome(frame:host.bounds); controls.autoresizingMask = [.width,.height]
        controls.onBegin = { [weak self] kind,p in
            guard let self else { return }; self.beginTransform(kind,at:p)
        }
        controls.onDrag = { [weak self] kind,p,shift in
            guard let self else { return }; self.updateTransform(kind,to:p,snap:shift)
        }
        controls.onEnd = { [weak self] in self?.endTransform() }
        controls.onResetRotation = { [weak self] in self?.resetRotation() }
        editor = input; clippingView = clip; transformView = transformed; chrome = controls
        document.commitPendingText = { [weak self] in self?.commit() }
        host.addSubview(clip); clip.addSubview(transformed); transformed.addSubview(input); host.addSubview(controls)
        resizeEditor(); host.window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location:(value.text as NSString).length,length:0))
        onChange?(); host.needsDisplay = true
    }
    func textDidChange(_ notification:Notification) { resizeEditor() }
    private func resizeEditor() {
        guard let editor,var value = mark else { return }
        value.text = String(decoding:editor.string.utf8,as:UTF8.self); mark = value
        updateEditorGeometry()
    }
    private func updateEditorGeometry() {
        guard let editor,let transformed = transformView,let geometry = editingGeometry else { return }
        let baseSize = geometry.box.size, anchor = geometry.corners[0]
        // frameRotation operates in the flipped parent's clockwise space;
        // bounds scaling uniformly transforms both glyphs and native hit tests.
        transformed.frameRotation = 0
        transformed.frame = CGRect(x:anchor.x-allowed.minX,y:anchor.y-allowed.minY,
                                   width:baseSize.width*geometry.scale,height:baseSize.height*geometry.scale)
        transformed.bounds = CGRect(origin:.zero,size:baseSize)
        transformed.frameRotation = geometry.angle
        editor.frame = CGRect(origin:.zero,size:baseSize)
        editor.layoutManager?.ensureLayout(for:editor.textContainer!)
        chrome?.geometry = geometry
        host?.window?.invalidateCursorRects(for:editor); clippingView?.needsDisplay = true
        host?.needsDisplay = true
        onDraftChange?()
    }
    // Shared gesture methods are exercised by detached native checks, using
    // host-space pointer coordinates just like the mouse-backed controls.
    func beginTransform(_ kind:TextTransformHandle,at point:CGPoint) {
        guard editor != nil else { return }
        if editor?.hasMarkedText() == true { editor?.unmarkText() }
        resizeEditor()
        guard let mark,let geometry = editingGeometry else { return }
        gesture = (mark,geometry,point)
    }
    func updateTransform(_ kind:TextTransformHandle,to point:CGPoint,snap:Bool = false) {
        guard let initial = gesture,var value = mark else { return }
        var geometry = initial.geometry
        switch kind {
        case .move:
            geometry.box.origin.x += point.x-initial.point.x; geometry.box.origin.y += point.y-initial.point.y
        case .scale:
            geometry = geometry.scaled(to:geometry.scaleForDrag(from:initial.point,to:point))
        case .rotate:
            let c = geometry.center
            let delta = atan2(point.y-c.y,point.x-c.x)-atan2(initial.point.y-c.y,initial.point.x-c.x)
            let angle = initial.geometry.angle+delta*180 / .pi
            geometry.angle = TextTransformGeometry.normalizedAngle(snap ? (angle/15).rounded()*15 : angle)
        }
        value.points = [CGPoint(x:(geometry.box.minX-imageOrigin.x)*scale,y:(geometry.box.minY-imageOrigin.y)*scale)]
        value.textScale = geometry.scale; value.textRotation = geometry.angle; mark = value
        updateEditorGeometry()
    }
    func endTransform() { gesture = nil; host?.window?.makeFirstResponder(editor) }
    func resetRotation() { mark?.textRotation = 0; updateEditorGeometry(); host?.window?.makeFirstResponder(editor) }
    func commit() { commit(restoreFocus:true) }
    private func commit(restoreFocus:Bool) {
        guard !finishing,let editor else { return }
        finishing = true
        if editor.hasMarkedText() { editor.unmarkText() }
        resizeEditor()
        guard let value = mark else { finishing = false; return }
        let old = document.marks.first { $0.id == value.id }
        if value.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            if old != nil { document.remove(id:value.id) }
        } else if let old {
            if old.text != value.text || old.points != value.points || old.textBoxWidth != value.textBoxWidth || old.textBoxHeight != value.textBoxHeight || old.textBoxMaxWidth != value.textBoxMaxWidth || old.textAutoSize != value.textAutoSize || old.fontSize != value.fontSize || old.textBold != value.textBold || old.color != value.color || old.textScale != value.textScale || old.textRotation != value.textRotation { document.replace(value) }
        } else { document.append(value) }
        finish(restoreFocus:restoreFocus)
    }
    func cancel() { guard !finishing,editor != nil else { return }; finishing = true; finish(restoreFocus:true) }
    private func finish(restoreFocus:Bool) {
        let old = editor; editor = nil; mark = nil; document.commitPendingText = nil
        old?.onResign = nil; old?.onCommit = nil; old?.onCancel = nil; old?.onAdjustSize = nil
        clippingView?.removeFromSuperview(); chrome?.removeFromSuperview(); clippingView = nil; transformView = nil; chrome = nil; gesture = nil
        if restoreFocus,let host { host.window?.makeFirstResponder(host) }
        finishing = false; host?.needsDisplay = true; onChange?()
    }
}

@MainActor private final class AnnotationTextTransformView:NSView { override var isFlipped:Bool { true } }
@MainActor private final class AnnotationTextClipView:NSView {
    var cornerRadius:CGFloat = 0
    override var isFlipped:Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? {
        let p = convert(point,from:superview)
        guard NSBezierPath(roundedRect:bounds,xRadius:cornerRadius,yRadius:cornerRadius).contains(p),
              let hit = super.hitTest(point),hit !== self else { return nil }
        return hit
    }
}
@MainActor private final class InlineAnnotationTextView:NSTextView {
    var onCommit:(() -> Void)?
    var onCancel:(() -> Void)?
    var onResign:(() -> Void)?
    var onAdjustSize: ((NSEvent) -> Bool)?
    override func scrollWheel(with event: NSEvent) {
        if !hasMarkedText(), onAdjustSize?(event) == true { return }
        super.scrollWheel(with: event)
    }
    override func cancelOperation(_ sender:Any?) { if hasMarkedText() { super.cancelOperation(sender) } else { onCancel?() } }
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 53,!hasMarkedText() { onCancel?(); return }
        if [36,76].contains(event.keyCode),event.modifierFlags.contains(.command) { onCommit?(); return }
        super.keyDown(with:event)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if [36,76].contains(event.keyCode),event.modifierFlags.contains(.command) { onCommit?(); return true }
        return super.performKeyEquivalent(with:event)
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder(); if resigned { onResign?() }; return resigned
    }
}
