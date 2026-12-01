import AppKit

/// Tests the real AppKit gesture handlers using only generated pixels and local events.
@MainActor enum AnnotationGestureChecks {
    static func run(directory: URL) throws -> [String: String] {
        let image = try fixture()
        let editorDocument = ImageDocument(image: image)
        let editor = CanvasView(document: editorDocument)
        let editorWindow = window(hosting: editor, size: CGSize(width: 840, height: 660))
        defer { editorWindow.close() }
        try snapshot(editor, to: nil) // Calculate the actual displayed image frame.
        try exercise(editor, document: editorDocument, assetToView: CGAffineTransform(translationX: 100, y: 80)) {
            try snapshot(editor, to: directory.appendingPathComponent("shape-resize-editor.png"))
        }
        try checkSizeScroll(editor, document: editorDocument, inside: CGPoint(x: 300, y: 240))

        guard let screen = NSScreen.main else { throw failure("Missing screen for selection fixture") }
        var settings = UserSettings()
        settings.captureInfo = false
        settings.captureMagnifier = false
        let capture = SelectionView(image: image, screen: screen, settings: settings)
        let captureWindow = window(hosting: capture, size: CGSize(width: 320, height: 200))
        defer { captureWindow.close() }
        capture.selection = CGRect(x: 16, y: 16, width: 288, height: 168)
        try exercise(capture, document: capture.document, assetToView: CGAffineTransform(scaleX: 0.5, y: 0.5)) {
            try snapshot(capture, to: directory.appendingPathComponent("shape-resize-capture.png"))
        }
        try checkSizeScroll(capture, document: capture.document, inside: CGPoint(x: 130, y: 84))

        let recordingDocument = ImageDocument(image: image)
        recordingDocument.tool = .mosaic
        let recording = RecordingAnnotationCanvas(document: recordingDocument)
        let recordingWindow = window(hosting: recording, size: CGSize(width: 320, height: 200))
        defer { recordingWindow.close() }
        recording.updateInteraction(isRecording: true)
        try checkSizeScroll(recording, document: recordingDocument, inside: CGPoint(x: 130, y: 84))

        return ["editorShapeAndPenGestures": "passed", "captureShapeAndPenGesturesAtTwoPixelsPerPoint": "passed",
                "newestShapeIdentityAndSingleUndo": "passed", "annotationSizeScrollInCaptureEditorAndRecording": "passed"]
    }

    private static func checkSizeScroll(_ view: NSView, document: ImageDocument, inside: CGPoint) throws {
        func scroll(_ vertical: Int32, horizontal: Int32 = 0, at point: CGPoint,
                    units: CGScrollEventUnit = .line, time: UInt64? = nil) throws {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
                                      wheel1: vertical, wheel2: horizontal, wheel3: 0),
                  let top = NSScreen.screens.first?.frame.maxY else { throw failure("Could not create annotation wheel event") }
            if let time { event.timestamp = time }
            // Encode the local point in the detached event's screen coordinate field.
            let local = view.convert(point, to: nil)
            event.location = CGPoint(x: local.x, y: top - local.y)
            guard let wheel = NSEvent(cgEvent: event) else { throw failure("Could not convert annotation wheel event") }
            view.scrollWheel(with: wheel)
        }

        let previousCursor = NSCursor.current
        defer { previousCursor.set() }
        document.tool = .mosaic
        document.obscureShape = .brush
        document.brushSize = 28
        document.append(document.makeMark(at: CGPoint(x: 30, y: 30)))
        let revision = document.revision
        try scroll(4, at: inside)
        try require(document.brushSize == 36 && document.makeMark(at: .zero, pixelScale: 2).width == 72 &&
                    document.marks.last?.width == 28 && document.revision == revision,
                    "Wheel resizing must affect only the next brush stroke")
        try require(NSCursor.current.image.size.width == 42, "The brush cursor did not resize immediately")
        try scroll(-20, at: inside, units: .pixel)
        try require(document.brushSize == 31, "Precise scroll did not shrink the brush")
        try scroll(0, horizontal: 4, at: inside)
        try scroll(4, at: CGPoint(x: -1, y: -1))
        try require(document.brushSize == 31, "Horizontal or outside scrolling resized the brush")

        let range = AnnotationDefaults.brushSizeRange
        for (value, delta, limit) in [(range.upperBound - 1, Int32(4), range.upperBound),
                                       (range.lowerBound + 1, Int32(-4), range.lowerBound)] {
            document.brushSize = value
            try scroll(delta, at: inside)
            try require(document.brushSize == limit, "Wheel sizing exceeded the brush limits")
        }
        document.obscureShape = .rectangle
        try scroll(4, at: inside)
        try require(document.brushSize == range.lowerBound, "Scrolling in rectangular mode resized the brush")

        document.tool = .number
        let number = document.makeMark(at: CGPoint(x: 70, y: 70), pixelScale: 2)
        document.append(number)
        let originalDiameter = document.numberDiameter
        let start = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        try scroll(3, at: inside, time: start)
        try scroll(2, at: inside, time: start + 100_000_000)
        try require(document.numberDiameter == originalDiameter + 5 &&
                    document.marks.last?.numberDiameter == (originalDiameter + 5) * 2 &&
                    document.marks.last?.points == number.points, "Wheel sizing did not resize the last number at its center")
        try scroll(-2, at: inside, time: start + 600_000_000)
        document.undo()
        try require(document.marks.last?.numberDiameter == (originalDiameter + 5) * 2,
                    "Separate wheel gestures were joined into one undo step")
        document.undo()
        try require(document.marks.last?.id == number.id && document.marks.last?.numberDiameter == number.numberDiameter,
                    "One undo did not reverse all ticks from the first gesture")

        for tool: MarkTool in [.pen, .arrow, .rectangle, .ellipse] {
            document.tool = tool
            let width = document.lineWidth
            let mark = document.makeMark(at: CGPoint(x: 110, y: 110), pixelScale: 2)
            document.append(mark)
            try scroll(4, at: inside)
            try require(document.lineWidth == width + 2 && document.marks.last?.id == mark.id &&
                        document.marks.last?.width == (width + 2) * 2, "Wheel did not resize the current tool's stroke width")
        }
        document.tool = .text
        let fontSize = document.fontSize
        try scroll(4, at: inside)
        try require(document.fontSize == fontSize + 4, "Wheel did not resize annotation text")
    }

    private static func exercise(_ view: NSView, document: ImageDocument, assetToView: CGAffineTransform,
                                 didResize: () throws -> Void) throws {
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, shift: Bool = false) throws {
            guard let window = view.window,
                  let event = NSEvent.mouseEvent(with: type,
                                                location: view.convert(CGPoint(x: x, y: y).applying(assetToView), to: nil),
                                                modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw failure("Could not create local annotation mouse event")
            }
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            case .leftMouseUp: view.mouseUp(with: event)
            default: throw failure("Unexpected local mouse event")
            }
        }

        document.tool = .rectangle
        try send(.leftMouseDown, 50, 55)
        try send(.leftMouseDragged, 120, 115)
        try send(.leftMouseUp, 120, 115)
        guard let first = document.marks.last, first.tool == .rectangle else { throw failure("Could not draw rectangle") }

        document.tool = .ellipse
        try send(.leftMouseDown, 240, 140)
        try send(.leftMouseDragged, 340, 200)
        try send(.leftMouseUp, 340, 200)
        guard let last = document.marks.last, last.tool == .ellipse else { throw failure("Could not draw ellipse") }

        let revision = document.revision
        try send(.leftMouseDown, 340, 170)
        try send(.leftMouseDragged, 372, 180)
        try send(.leftMouseDragged, 400, 185)
        try require(document.revision == revision && document.marks.last?.rect == last.rect,
                    "Dragging a shape committed to the document before mouse-up")
        try send(.leftMouseUp, 400, 185)
        let stretched = CGRect(x: 240, y: 140, width: 160, height: 60)
        try require(document.marks.count == 2 && document.marks.first?.rect == first.rect &&
                    document.marks.last?.id == last.id && document.marks.last?.rect == stretched &&
                    document.revision == revision + 1, "Dragging the ellipse's side did not resize only the newest mark")

        try send(.leftMouseDown, 400, 200)
        try send(.leftMouseDragged, 480, 230, shift: true)
        try send(.leftMouseUp, 480, 230, shift: true)
        let uniform = CGRect(x: 240, y: 140, width: 240, height: 90)
        try require(document.marks.last?.rect == uniform, "Shift failed to keep the ellipse aspect ratio and opposite corner")
        document.undo()
        try require(document.marks.last?.rect == stretched, "One undo did not restore the previous shape")
        document.redo()
        try require(document.marks.last?.rect == uniform, "Redo did not restore the resized shape")
        try didResize()

        document.tool = .pen
        try send(.leftMouseDown, 100, 280, shift: true)
        try send(.leftMouseDragged, 155, 290, shift: true)
        try send(.leftMouseDragged, 185, 315, shift: true)
        try send(.leftMouseDragged, 210, 318)
        try send(.leftMouseDragged, 214, 359, shift: true)
        try send(.leftMouseUp, 214, 359)
        let expected = [CGPoint(x: 100, y: 280), CGPoint(x: 100, y: 280), CGPoint(x: 185, y: 280),
                        CGPoint(x: 210, y: 318), CGPoint(x: 210, y: 359)]
        try require(document.marks.last?.tool == .pen && document.marks.last?.points == expected,
                    "Shift/freehand transitions did not produce horizontal, free, and vertical pen segments")
    }

    private static func window(hosting view: NSView, size: CGSize) -> NSWindow {
        let rect = CGRect(origin: CGPoint(x: 40, y: 50), size: size)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.frame = CGRect(origin: .zero, size: size)
        return window
    }

    private static func snapshot(_ view: NSView, to url: URL?) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw failure("Cannot render gesture fixture") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let url, let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: url) }
    }

    private static func fixture() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Cannot create gesture fixture")
        }
        context.setFillColor(NSColor(white: 0.96, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
        guard let image = context.makeImage() else { throw failure("Cannot create gesture fixture image") }
        return image
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.annotation-gestures", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
