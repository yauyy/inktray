import AppKit

/// Detached native views and generated pixels only; no desktop input or TCC.
@MainActor enum InlineTextEditorChecks {
    static func run(directory:URL) throws -> [String:Any] {
        let fixtures = directory.appendingPathComponent("inline-text-fixtures",isDirectory:true)
        try FileManager.default.createDirectory(at:fixtures,withIntermediateDirectories:true)
        guard let bitmap = CGContext(data:nil,width:1200,height:800,bitsPerComponent:8,bytesPerRow:0,
                                     space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Cannot create fixture") }
        bitmap.setFillColor(NSColor.white.cgColor); bitmap.fill(CGRect(x:0,y:0,width:1200,height:800))
        guard let image = bitmap.makeImage() else { throw failure("Cannot create fixture image") }
        let document = ImageDocument(image:image); document.tool = .text
        let host = FixtureHost(frame:CGRect(x:0,y:0,width:600,height:400))
        let editor = AnnotationTextEditor(host:host,document:document)
        let allowed = CGRect(x:20,y:20,width:550,height:350), imageOrigin = CGPoint(x:20,y:10), origin = CGPoint(x:150,y:100)
        editor.begin(at:origin,pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin,cornerRadius:12)
        let input = try textView(in:host)
        let empty = try geometry(editor)
        input.string = "内容自适应"
        editor.textDidChange(Notification(name:NSText.didChangeNotification,object:input))
        let short = try geometry(editor)
        try require(short.box.width > empty.box.width && short.box.origin == origin,"Typing does not grow the intrinsic box at its anchor")
        input.string = "内容自适应\n第二行"
        editor.textDidChange(Notification(name:NSText.didChangeNotification,object:input))
        let multiline = try geometry(editor)
        try require(multiline.box.height > short.box.height,"Explicit newline did not grow the text box")
        input.string = String(repeating:"长文字保持内容决定宽度",count:8)
        editor.textDidChange(Notification(name:NSText.didChangeNotification,object:input))
        let long = try geometry(editor)
        try require(long.box.width > allowed.width && long.box.height < multiline.box.height,"Text unexpectedly wraps at a manually fixed selection width")
        input.string = "内容自适应"
        editor.textDidChange(Notification(name:NSText.didChangeNotification,object:input))
        try require(close(try geometry(editor).box,short.box),"Deleting text did not shrink its intrinsic box")
        let fontSize = document.fontSize
        let wheel = try fontWheel()
        input.scrollWheel(with: wheel)
        let resized = try geometry(editor)
        try require(document.fontSize > fontSize && input.font?.pointSize == document.fontSize &&
                    editor.editingMark?.fontSize == document.fontSize * 2 && resized.box.width > short.box.width &&
                    resized.box.origin == short.box.origin && document.marks.isEmpty,
                    "Scrolling over inline text did not resize its draft at the same anchor")
        document.fontSize = fontSize
        try nativeHitTesting(host:host,input:input,editor:editor,allowed:allowed)
        try snapshot(host:host,to:fixtures.appendingPathComponent("auto-text-controls.png"))
        editor.commit()
        let original = try firstMark(document), originalPixels = try pixels(document)
        let revision = document.revision
        editor.begin(at:origin,pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        editor.commit()
        try require(document.revision == revision && (try pixels(document)) == originalPixels,"Reopening unchanged text changed undo history or pixels")

        // Move then rotate, exercising the actual gesture path used by borders.
        editor.begin(at:CGPoint(x:origin.x+4,y:origin.y+4),pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        let beforeMove = try geometry(editor), border = beforeMove.topMiddle
        editor.beginTransform(.move,at:border)
        try textView(in:host).scrollWheel(with: wheel)
        try require(document.fontSize == fontSize, "Scrolling changed the font during a text transform")
        editor.updateTransform(.move,to:CGPoint(x:border.x+35,y:border.y+25)); editor.endTransform()
        let moved = try geometry(editor)
        try require(close(moved.box.origin,CGPoint(x:beforeMove.box.minX+35,y:beforeMove.box.minY+25)) && moved.box.size == beforeMove.box.size && moved.scale == 1,"Border drag resized or changed text instead of translating")
        editor.beginTransform(.rotate,at:moved.rotationPoint)
        let initialVector = CGPoint(x:moved.rotationPoint.x-moved.center.x,y:moved.rotationPoint.y-moved.center.y)
        let radians = CGFloat(38)*CGFloat.pi/180
        let rotatedPointer = CGPoint(x:moved.center.x+cos(radians)*initialVector.x-sin(radians)*initialVector.y,
                                     y:moved.center.y+sin(radians)*initialVector.x+cos(radians)*initialVector.y)
        editor.updateTransform(.rotate,to:rotatedPointer,snap:true); editor.endTransform()
        let rotated = try geometry(editor)
        try require(abs(rotated.angle-45)<0.01 && close(rotated.center,moved.center),"Rotation snapping or center preservation failed")
        try nativeTransformMatchesRenderer(host:host,input:try textView(in:host),editor:editor)
        try nativeHitTesting(host:host,input:textView(in:host),editor:editor,allowed:allowed)
        editor.beginTransform(.scale,at:rotated.scalePoint)
        let anchor = rotated.corners[0], target = CGPoint(x:anchor.x+(rotated.scalePoint.x-anchor.x)*1.7,y:anchor.y+(rotated.scalePoint.y-anchor.y)*1.7)
        editor.updateTransform(.scale,to:target); editor.endTransform()
        let scaled = try geometry(editor)
        try require(abs(scaled.scale-1.7)<0.001 && scaled.angle == 45 && close(scaled.corners[0],anchor) && scaled.box.size == rotated.box.size,
                    "Scaling distorted dimensions or lost the rotated anchor/angle")
        try nativeTransformMatchesRenderer(host:host,input:textView(in:host),editor:editor)
        try nativeHitTesting(host:host,input:textView(in:host),editor:editor,allowed:allowed)
        try snapshot(host:host,to:fixtures.appendingPathComponent("rotated-scaled-editor.png"))
        editor.commit()
        let transformed = try firstMark(document), transformedPixels = try pixels(document)
        try require(transformed.textScale == scaled.scale && transformed.textRotation == 45 && transformed.text == original.text && transformedPixels != originalPixels,"Commit lost a transform or duplicated/changed text")
        if let rendered = document.flattened(),let data = NSBitmapImageRep(cgImage:rendered).representation(using:.png,properties:[:]) { try data.write(to:fixtures.appendingPathComponent("rotated-scaled-export.png")) }
        let hit = scaled.center
        try require(ImageRenderer.textHitTest(transformed,point:CGPoint(x:(hit.x-imageOrigin.x)*2,y:(hit.y-imageOrigin.y)*2)),"Renderer cannot hit rotated text")
        let transformedRevision = document.revision
        editor.begin(at:hit,pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        try require(editor.editingMarkID == transformed.id && close(try geometry(editor).box,scaled.box),"Rotated hit creates a second annotation or changes its layout")
        editor.commit()
        try require(document.revision == transformedRevision && (try pixels(document)) == transformedPixels,"Unchanged transformed edit mutates pixels/history")
        document.undo()
        try require(try pixels(document) == originalPixels && document.marks[0].id == original.id,"Undo did not restore original text geometry")
        document.redo()
        try require(try pixels(document) == transformedPixels,"Redo did not restore transformed pixels")

        editor.begin(at:hit,pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        let cancelRevision = document.revision, active = try textView(in:host)
        active.string = "取消这次修改"; editor.textDidChange(Notification(name:NSText.didChangeNotification,object:active))
        editor.resetRotation(); editor.cancel()
        try require(document.revision == cancelRevision && (try pixels(document)) == transformedPixels && host.subviews.isEmpty,"Cancel changed the saved text or leaked editing controls")
        editor.begin(at:hit,pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        try textView(in:host).string = ""; editor.commit()
        try require(document.marks.isEmpty,"Clearing text did not remove its annotation")
        document.undo(); try require(try pixels(document) == transformedPixels,"Undo after clearing text lost its transform")

        // Programmatic composition checks the real NSTextInputClient path. This
        // is not a claim of physical keyboard/Chinese candidate-window acceptance.
        editor.begin(at:CGPoint(x:70,y:250),pixelScale:2,allowedRect:allowed,imageOrigin:imageOrigin)
        let composition = try textView(in:host)
        composition.setMarkedText("中文候选",selectedRange:NSRange(location:4,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
        composition.scrollWheel(with: wheel)
        try require(document.fontSize == fontSize && composition.hasMarkedText(), "Scrolling interrupted marked-text composition")
        editor.commit()
        try require(document.marks.last?.text == "中文候选","Committing a native composition lost its text")
        return ["contentDrivenSizingAndExplicitNewlines":"passed","noManualWidthResizeControls":"passed",
                "borderMoveKeepsTextSize":"passed","rotatedNativeHitTesting":"passed","rotation15DegreeSnap":"passed",
                "uniformScaleKeepsRotatedTopLeft":"passed","nativeCoordinatesMatchRenderer":"passed",
                "unchangedReeditPreservesHistoryAndPixels":"passed","transformCommitUndoRedoCancelClear":"passed",
                "nativeMarkedTextCommit":"passed: programmatic NSTextInputClient","selectionClippingAndTransparentHitTesting":"passed",
                "inlineFontWheelSizing":"passed",
                "nativeEditorSnapshots":"inline-text-fixtures/auto-text-controls.png; inline-text-fixtures/rotated-scaled-editor.png",
                "transformedExport":"inline-text-fixtures/rotated-scaled-export.png","physicalIME":"not executed by these fixture checks"]
    }
    private static func fontWheel() throws -> NSEvent {
        guard let raw = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                wheel1: 4, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: raw) else { throw failure("Cannot create font wheel event") }
        return event
    }
    private static func geometry(_ editor:AnnotationTextEditor) throws -> TextTransformGeometry {
        guard let value = editor.editingGeometry else { throw failure("No active text geometry") }; return value
    }
    private static func nativeTransformMatchesRenderer(host:NSView,input:NSTextView,editor:AnnotationTextEditor) throws {
        let expected = try geometry(editor).corners
        let points = [CGPoint.zero,CGPoint(x:input.bounds.maxX,y:0),CGPoint(x:input.bounds.maxX,y:input.bounds.maxY),CGPoint(x:0,y:input.bounds.maxY)]
        for (point,wanted) in zip(points,expected) { try require(close(input.convert(point,to:host),wanted),"Native transformed point diverges from export geometry") }
    }
    private static func nativeHitTesting(host:NSView,input:NSTextView,editor:AnnotationTextEditor,allowed:CGRect) throws {
        guard let controls:TextBoxResizeChrome = find(in:host) else { throw failure("Missing transform chrome") }
        try require(controls.subviews.count == 2,"Text exposes obsolete directional resize handles")
        for grip in controls.subviews {
            let center = grip.convert(CGPoint(x:grip.bounds.midX,y:grip.bounds.midY),to:host)
            if allowed.contains(center) { try require(host.hitTest(host.convert(center,to:host.superview)) === grip,"Transform handle is not clickable") }
        }
        let geometry = try geometry(editor), center = geometry.center
        try require(host.hitTest(host.convert(center,to:host.superview)) === input,"Transparent chrome intercepts text editing")
        let border = geometry.topMiddle
        try require(host.hitTest(host.convert(border,to:host.superview)) === controls,"Text border does not move the annotation")
        try require(host.hitTest(host.convert(CGPoint(x:allowed.minX-2,y:allowed.minY-2),to:host.superview)) === host,"Clipped editor intercepts input outside selection")
    }
    private static func snapshot(host:NSView,to url:URL) throws {
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { throw failure("Cannot snapshot native text editor") }
        host.cacheDisplay(in:host.bounds,to:bitmap)
        guard let data = bitmap.representation(using:.png,properties:[:]) else { throw failure("Cannot encode snapshot") }; try data.write(to:url)
    }
    private static func pixels(_ document:ImageDocument) throws -> Data {
        guard let image = document.flattened(),let bytes = image.dataProvider?.data else { throw failure("Cannot render text") }; return bytes as Data
    }
    private static func firstMark(_ document:ImageDocument) throws -> ImageMark { guard let mark = document.marks.first else { throw failure("Missing text mark") }; return mark }
    private static func find<T:NSView>(in view:NSView) -> T? { for child in view.subviews { if let match = child as? T { return match }; if let nested:T = find(in:child) { return nested } }; return nil }
    private static func textView(in view:NSView) throws -> NSTextView { guard let text:NSTextView = find(in:view) else { throw failure("Missing native text editor") }; return text }
    private static func close(_ a:CGPoint,_ b:CGPoint) -> Bool { hypot(a.x-b.x,a.y-b.y)<0.01 }
    private static func close(_ a:CGRect,_ b:CGRect) -> Bool { close(a.origin,b.origin) && abs(a.width-b.width)<0.01 && abs(a.height-b.height)<0.01 }
    private static func require(_ condition:Bool,_ message:String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message:String) -> NSError { NSError(domain:"self-check.inline-text",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    private final class FixtureHost:NSView { override var isFlipped:Bool { true }; override func draw(_ dirtyRect:NSRect) { NSColor.white.setFill(); bounds.fill() } }
}
