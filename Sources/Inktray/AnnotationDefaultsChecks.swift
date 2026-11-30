import AppKit

/// Stroke width: restyles the most recent shape / pen / arrow, coalesces a
/// slider drag into one undo step, and persists as the default for later work.
@MainActor enum AnnotationDefaultsChecks {
    static func run(directory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)) throws -> [String: Any] {
        guard let image = blank() else { throw failure("Fixture image failed") }

        // Most recent mark of the same family follows the slider, at its own pixel scale.
        let doc = ImageDocument(image: image)
        doc.tool = .rectangle; doc.lineWidth = 5
        var older = doc.makeMark(at: CGPoint(x: 10, y: 10), pixelScale: 2); older.points[1] = CGPoint(x: 60, y: 60); doc.append(older)
        var latest = doc.makeMark(at: CGPoint(x: 80, y: 10), pixelScale: 2); latest.points[1] = CGPoint(x: 140, y: 60); doc.append(latest)
        let undoDepthBefore = doc.revision
        for width: CGFloat in [6, 7.5, 9] { doc.lineWidth = width } // one continuous slider drag
        try require(doc.liveAdjustedMark?.id == doc.marks.last?.id, "The mark being resized is not exposed for region-only redraw")
        try require(doc.marks.last?.width == 18 && doc.marks.first?.width == 10, "Width change did not restyle only the latest shape")
        doc.endLiveAdjustment()
        try require(doc.liveAdjustedMark == nil, "Ending the adjustment kept the region-only redraw active")
        doc.undo()
        try require(doc.marks.last?.width == 10, "A continuous width drag took more than one undo step")
        doc.redo()
        try require(doc.marks.last?.width == 18 && doc.revision > undoDepthBefore, "Redo did not restore the adjusted width")

        // Rectangle and ellipse share the shape family; pen and arrow do not.
        doc.tool = .ellipse; doc.lineWidth = 4
        try require(doc.marks.last?.width == 8, "Shape family did not include the ellipse/rectangle pair")
        doc.tool = .pen; doc.lineWidth = 12
        try require(doc.marks.last?.width == 8, "Switching to the pen restyled an earlier shape")
        var pen = doc.makeMark(at: CGPoint(x: 20, y: 90), pixelScale: 2); pen.points += [CGPoint(x: 40, y: 95), CGPoint(x: 70, y: 100)]; doc.append(pen)
        doc.lineWidth = 3
        // Each tool keeps its own width: the pen at 3 left shapes at 4 and arrows at 5.
        doc.tool = .rectangle
        try require(doc.lineWidth == 4 && doc.marks.last?.width == 6, "Switching to shapes did not show the shape width, or restyled the pen")
        doc.tool = .arrow
        try require(doc.lineWidth == 5, "Arrow width changed with another tool")
        doc.lineWidth = 7
        doc.tool = .ellipse
        try require(doc.lineWidth == 4, "Changing the arrow width changed the shape width")
        doc.tool = .pen
        try require(doc.lineWidth == 3 && doc.annotationDefaults.arrowLineWidth == 7 && doc.annotationDefaults.shapeLineWidth == 4,
                    "Per-tool widths were not kept separately")
        try require(doc.marks.last?.width == 6 && doc.marks.last?.tool == .pen, "Pen stroke width did not follow the slider")

        // Applying saved defaults never restyles or reports a user change.
        var reported = 0
        doc.onAnnotationDefaultsChange = { reported += 1 }
        doc.applyAnnotationDefaults(AnnotationDefaults(penLineWidth: 11, brushSize: 40, numberDiameter: 50))
        try require(doc.marks.last?.width == 6 && reported == 0 && doc.lineWidth == 11 && doc.brushSize == 40 && doc.numberDiameter == 50,
                    "Applying defaults restyled a mark or was reported as a user change")
        doc.lineWidth = 10; doc.brushSize = 44
        try require(reported == 2, "User width changes were not reported for saving")

        // Separate adjustments are separate undo steps; typed values may go
        // below the 0.5 pt slider minimum.
        doc.endLiveAdjustment()
        doc.lineWidth = 0.3
        try require(abs((doc.marks.last?.width ?? 0) - 0.6) < 0.0001, "A typed 0.3 pt width was not applied at its pixel scale")
        doc.undo()
        try require(doc.marks.last?.width == 20, "A second adjustment was merged into the earlier undo step")

        // Number labels follow the size control the same way.
        doc.tool = .number; doc.numberDiameter = 30
        var number = doc.makeMark(at: CGPoint(x: 200, y: 120), pixelScale: 2); number.text = "1"; doc.append(number)
        for size: CGFloat in [34, 40.5] { doc.numberDiameter = size }
        doc.endLiveAdjustment()
        try require(doc.marks.last?.numberDiameter == 81, "Number size did not restyle the latest number label")
        doc.undo()
        try require(doc.marks.last?.numberDiameter == 60, "Number size drag was not one undo step")
        doc.tool = .pen; doc.numberDiameter = 70
        try require(doc.marks.last?.numberDiameter == 60, "Number size restyled a label while another tool was active")

        // Slider stops at 0.5; typed values ignore the slider range, keep one
        // decimal, accept comma or full-width digits, and stay positive.
        try require(AnnotationDefaults.lineWidthRange.lowerBound == 0.5, "Width slider minimum is not 0.5")
        let range = AnnotationDefaults.inputRange
        let parsed = [NumericInputField.parse("0.01", range: range), NumericInputField.parse("2,345", range: range),
                      NumericInputField.parse("３pt", range: range), NumericInputField.parse("0", range: range),
                      NumericInputField.parse("45.67", range: range), NumericInputField.parse("abc", range: range)]
        try require(parsed == [0.1, 2.3, 3, 0.1, 45.7, nil], "Typed width parsing is wrong: \(parsed)")
        try require([NumericInputField.format(5), NumericInputField.format(0.5), NumericInputField.format(12.34), NumericInputField.format(45.7)] == ["5", "0.5", "12.3", "45.7"],
                    "Width formatting is wrong")

        // Persistence: legacy settings fall back, out-of-range values clamp.
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        let clamped = try JSONDecoder().decode(UserSettings.self, from: Data("{\"annotationLineWidth\":0.001,\"annotationBrushSize\":5000,\"annotationNumberDiameter\":12.34}".utf8))
        let shared = try JSONDecoder().decode(UserSettings.self, from: Data("{\"annotationLineWidth\":7}".utf8)).annotationDefaults
        try require(shared.shapeLineWidth == 7 && shared.penLineWidth == 7 && shared.arrowLineWidth == 7,
                    "A width saved before per-tool widths was not used as every tool's starting width")
        try require(legacy.annotationDefaults == AnnotationDefaults() && clamped.annotationLineWidth == 0.1 && clamped.annotationBrushSize == 999 && clamped.annotationNumberDiameter == 12.3,
                    "Saved width defaults do not migrate or clamp")
        // A fresh store per run, so an earlier run's saved widths cannot mask a failure.
        let store = directory.appendingPathComponent("annotation-defaults-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        let model = AppModel(storeDirectory: store)
        let capture = model.prepareCaptureSession()
        defer { capture.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        capture.startFixture(image)
        guard let view = NSApp.windows.first(where: { !existing.contains(ObjectIdentifier($0)) && $0.contentView is SelectionView })?.contentView as? SelectionView else {
            throw failure("Missing capture fixture surface")
        }
        try require(view.document.lineWidth == 5, "New capture did not start from the saved default")
        view.document.tool = .pen; view.document.lineWidth = 8.5; view.document.brushSize = 50; view.document.numberDiameter = 44
        try require(model.settings.annotationDefaults == AnnotationDefaults(penLineWidth: 8.5, brushSize: 50, numberDiameter: 44), "Capture size change did not reach the settings")
        // Typing into the width field inside the capture overlay: Return applies
        // the value to the latest stroke and hands focus back to the canvas.
        view.selection = CGRect(x: 40, y: 40, width: 260, height: 180); view.onChange?()
        var stroke = view.document.makeMark(at: CGPoint(x: 100, y: 100), pixelScale: 2); stroke.points += [CGPoint(x: 160, y: 140), CGPoint(x: 220, y: 150)]
        view.document.append(stroke)
        view.onChange?(); view.layoutSubtreeIfNeeded()
        func fields(_ root: NSView) -> [NSTextField] { root.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields($0) } }
        guard let options = view.subviews.first(where: { $0.identifier?.rawValue == "capture-options" && !$0.isHidden }),
              let field = fields(options).first(where: { $0.isEditable }), let window = view.window else { throw failure("Width field is not in the capture options") }
        window.makeKeyAndOrderFront(nil)
        try require(window.makeFirstResponder(field), "Width field cannot take focus in the capture overlay")
        guard let editor = field.currentEditor() as? NSTextView else { throw failure("Width field has no editor") }
        editor.selectAll(nil); editor.insertText("26.37", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try require(view.document.lineWidth == 26.4 && abs((view.document.marks.last?.width ?? 0) - 52.8) < 0.0001,
                    "Typed width beyond the slider did not apply with one decimal: \(view.document.lineWidth)")
        try require(window.firstResponder === view && field.stringValue == "26.4", "Return did not hand focus back to the canvas")
        try require(window.makeFirstResponder(field), "Width field cannot regain focus")
        guard let editor2 = field.currentEditor() as? NSTextView else { throw failure("Width field has no editor") }
        editor2.doCommand(by: #selector(NSResponder.moveUp(_:)))
        try require(view.document.lineWidth == 26.9, "Up arrow in the width field did not step by 0.5")
        editor2.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try require(window.firstResponder === view && view.window?.isVisible == true, "Esc in the width field closed the capture or kept focus")
        view.document.lineWidth = 8.5
        model.flushAnnotationDefaults()
        let reloaded = AppModel(storeDirectory: store)
        try require(reloaded.settings.annotationDefaults == AnnotationDefaults(penLineWidth: 8.5, brushSize: 50, numberDiameter: 44), "Size defaults were not saved")
        let fresh = SelectionView(image: image, screen: view.screen, settings: reloaded.settings)
        fresh.document.tool = .rectangle
        try require(fresh.document.lineWidth == 5, "The saved pen width leaked into the shape tool")
        fresh.document.tool = .pen
        try require(fresh.document.lineWidth == 8.5, "The saved pen width was not restored for the pen")
        let next = SelectionView(image: image, screen: view.screen, settings: reloaded.settings)
        reloaded.setDocument(ImageDocument(image: image), navigate: false)
        try require(next.document.annotationDefaults == reloaded.settings.annotationDefaults && reloaded.document?.annotationDefaults == reloaded.settings.annotationDefaults,
                    "Later captures or the editor did not use the saved width")

        return [
            "latestSameFamilyMarkRestyled": "passed",
            "olderMarksUntouched": "passed",
            "continuousDragIsOneUndoStep": "passed",
            "otherFamilyNotRestyled": "passed",
            "widthPerToolIndependent": "passed",
            "legacySharedWidthMigratesToEveryTool": "passed",
            "defaultsApplyWithoutRestyling": "passed",
            "sliderMinimum05TypedBelowAndSeparateUndoSteps": "passed",
            "numberSizeRestylesLatestLabel": "passed",
            "typedValueParsingAndFormatting": "passed",
            "typedValueInCaptureOverlay": "passed: field editor commands, not physical typing",
            "settingsMigrationAndClamp": "passed",
            "captureChangeSavedAndReused": "passed",
            "method": "direct document/model calls with generated fixtures; slider drag is simulated by successive values"
        ]
    }
    private static func blank() -> CGImage? {
        let c = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.setFillColor(NSColor.white.cgColor); c?.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        return c?.makeImage()
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.annotation-defaults", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
