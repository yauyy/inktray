import AppKit

/// Local AppKit events over a generated image, without starting a recording.
@MainActor enum RecordingAnnotationInteractionChecks {
    static func run() throws -> [String: Any] {
        guard let image = CGContext(data: nil, width: 240, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() else {
            throw failure("Cannot create recording annotation fixture")
        }
        let document = ImageDocument(image: image)
        let older = ImageMark(tool: .rectangle, points: [CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 45)], color: .systemRed, width: 3)
        let newest = ImageMark(tool: .ellipse, points: [CGPoint(x: 80, y: 70), CGPoint(x: 120, y: 90)], color: .systemRed, width: 3)
        document.append(older)
        document.append(newest)
        document.tool = .ellipse

        let previousKey = NSApp.keyWindow
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: document.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = RecordingAnnotationCanvas(document: document)
        window.contentView = canvas
        canvas.frame = CGRect(origin: .zero, size: document.size)
        defer {
            window.close()
            if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) }
        }
        var snapshot: RecordingAnnotationSnapshot?
        canvas.onAnnotations = { snapshot = $0 }
        snapshot = try canvas.configure(outputSize: document.size)
        guard snapshot?.layers.count == 2 else { throw failure("Recording did not prepare inherited layers before activation") }
        canvas.updateInteraction(isRecording: true)

        func event(_ type: NSEvent.EventType, _ point: CGPoint, shift: Bool = false) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
                                                 modifierFlags: shift ? [.shift] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw failure("Cannot make local recording annotation event")
            }
            return event
        }

        let originalRevision = document.revision
        let grip = CGPoint(x: 120, y: 90), endpoint = CGPoint(x: 160, y: 110)
        canvas.mouseDown(with: try event(.leftMouseDown, grip))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 145, y: 92)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, endpoint, shift: true))
        var resized = newest
        resized.points[1] = endpoint
        guard document.revision == originalRevision, document.marks.last?.rect == newest.rect,
              let layers = snapshot?.layers, layers.count == 2,
              let expected = try RecordingAnnotationLayer.make(from: resized, base: image, outputSize: document.size),
              let pixels = layers.last?.image.dataProvider?.data, let expectedPixels = expected.image.dataProvider?.data,
              layers.last?.rect == expected.rect, pixels as Data == expectedPixels as Data else {
            throw failure("Resize preview did not replace the last recorded layer cleanly")
        }
        canvas.mouseUp(with: try event(.leftMouseUp, endpoint, shift: true))
        guard document.revision == originalRevision + 1, document.marks.first?.rect == older.rect,
              document.marks.last?.rect == resized.rect else { throw failure("Recording resize did not commit once") }
        document.undo()
        guard document.marks.last?.rect == newest.rect else { throw failure("Recording resize undo did not restore the shape") }

        document.tool = .pen
        canvas.updateInteraction(isRecording: true)
        let start = CGPoint(x: 30, y: 20), free = CGPoint(x: 88, y: 50), end = CGPoint(x: 90, y: 100)
        canvas.mouseDown(with: try event(.leftMouseDown, start, shift: true))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 65, y: 37), shift: true))
        canvas.mouseDragged(with: try event(.leftMouseDragged, free))
        canvas.mouseDragged(with: try event(.leftMouseDragged, end, shift: true))
        canvas.mouseUp(with: try event(.leftMouseUp, end, shift: true))
        guard document.marks.last?.points == [start, start, CGPoint(x: 65, y: 20), free, CGPoint(x: 88, y: 100)] else {
            throw failure("Recording pen did not switch between horizontal, freehand and vertical segments")
        }

        document.tool = .mosaic
        document.obscureShape = .rectangle
        let beforeEmptyMask = document.revision
        canvas.mouseDown(with: try event(.leftMouseDown, start))
        canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 90, y: start.y)))
        guard document.revision == beforeEmptyMask else { throw failure("An empty mask gesture interrupted recording") }

        document.tool = .number
        canvas.updateInteraction(isRecording: true)
        for point in [start, end] {
            canvas.mouseDown(with: try event(.leftMouseDown, point))
            canvas.mouseUp(with: try event(.leftMouseUp, point))
        }
        document.tool = .text
        canvas.updateInteraction(isRecording: true)
        canvas.mouseDown(with: try event(.leftMouseDown, free))
        guard let editor = window.firstResponder as? NSTextView else { throw failure("Missing recording text editor") }
        editor.insertText("第一幕", replacementRange: NSRange(location: NSNotFound, length: 0))
        canvas.clearAnnotations()
        guard document.marks.isEmpty, snapshot?.layers.isEmpty == true, document.commitPendingText == nil,
              document.nextNumber == 3 else { throw failure("Clearing left recording layers or restarted numbering") }
        canvas.clearAnnotations()
        document.undo()
        guard document.marks.last?.text == "第一幕", document.marks.count == 6, snapshot?.layers.count == 6 else {
            throw failure("Undo did not restore all marks and pending text in one step")
        }
        document.redo()
        document.tool = .number
        canvas.updateInteraction(isRecording: true)
        canvas.mouseDown(with: try event(.leftMouseDown, free))
        canvas.mouseUp(with: try event(.leftMouseUp, free))
        guard document.marks.count == 1, document.marks.first?.text == "3", snapshot?.layers.count == 1 else {
            throw failure("New recording number or layers incorrect after clear and redo")
        }
        canvas.clearAnnotations()
        guard document.nextNumber == 4 else { throw failure("Second clear lost numbering") }
        document.undo()
        document.undo()
        guard document.nextNumber == 3 else { throw failure("Undo across a clear lost the number base") }
        document.resetAnnotations(on: image)
        guard document.nextNumber == 1 else { throw failure("A new capture inherited the previous recording number") }

        let invalid = ImageDocument(image: image)
        invalid.append(ImageMark(tool: .mosaic, points: [], color: .black, width: 20, obscureShape: .brush))
        let invalidCanvas = RecordingAnnotationCanvas(document: invalid)
        do {
            _ = try invalidCanvas.configure(outputSize: invalid.size)
            throw failure("An invalid inherited mask was silently omitted at startup")
        } catch is RecordingFailure {}

        return ["initialLayerPreparationAndInvalidMaskRejection": "passed",
                "clearAnnotations": "passed: draft text, shapes, repeated clear, undo, redo, continued numbering and reset",
                "resizeReplacesNewestEncodedLayerWithoutGuides": "passed",
                "resizeCommitsOneUndoStep": "passed", "shiftPenSwitchesWhileDrawing": "passed"]
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.recording-annotation-interaction", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
