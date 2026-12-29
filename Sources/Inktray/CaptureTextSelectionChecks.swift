import AppKit

/// Exercises screenshot in-place text recognition, mouse drag/click selection,
/// keyboard copy/select-all/Escape, context menus, and blank-space dragging using
/// generated pixels and local AppKit events.
@MainActor enum CaptureTextSelectionChecks {
    static func run(directory: URL? = nil) throws -> [String: Any] {
        guard NSScreen.main != nil else { throw failure("Missing screen") }
        let previousKey = NSApp.keyWindow
        defer { if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) } }

        // 1. Reading-order sorting and whitespace character box interpolation.
        let unsorted = [
            RecognizedTextLine(normalizedRect: CGRect(x: 0.55, y: 0.12, width: 0.30, height: 0.08),
                               text: "Right", characterRects: uniformRects(count: 5, in: CGRect(x: 0.55, y: 0.12, width: 0.30, height: 0.08))),
            RecognizedTextLine(normalizedRect: CGRect(x: 0.08, y: 0.40, width: 0.30, height: 0.08),
                               text: "Lower", characterRects: uniformRects(count: 5, in: CGRect(x: 0.08, y: 0.40, width: 0.30, height: 0.08))),
            RecognizedTextLine(normalizedRect: CGRect(x: 0.08, y: 0.11, width: 0.30, height: 0.08),
                               text: "Left", characterRects: uniformRects(count: 4, in: CGRect(x: 0.08, y: 0.11, width: 0.30, height: 0.08)))
        ]
        let sorted = SystemOCR.sortLinesInReadingOrder(unsorted)
        try require(sorted.map(\.text) == ["Left", "Right", "Lower"], "Reading-order sort misordered rows or columns: \(sorted.map(\.text))")

        let filled = SystemOCR.fillCharacterRects(
            [CGRect(x: 0.1, y: 0.2, width: 0.1, height: 0.1), nil, CGRect(x: 0.3, y: 0.2, width: 0.1, height: 0.1)],
            lineRect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        )
        try require(filled.count == 3 && abs(filled[1].minX - 0.2) < 0.001 && abs(filled[1].width - 0.1) < 0.001,
                    "Whitespace character box interpolation failed: \(filled)")

        // 2. Real Vision OCR line & per-character box extraction + redaction safety.
        let image = try makeTextFixture(size: CGSize(width: 900, height: 560))
        let directLines = try SystemOCR.recognizeSelectableLines(image)
        try require(directLines.count >= 2 && directLines.allSatisfy { !$0.text.isEmpty && $0.characterRects.count == $0.text.count },
                    "Vision selectable line recognition lost character bounds")
        let fullDirect = directLines.map(\.text).joined(separator: "\n")
        try require(fullDirect.contains("Hello") && fullDirect.contains("World") && fullDirect.contains("48271359"),
                    "Vision selectable line recognition missed expected tokens: \(fullDirect)")
        try require(!fullDirect.contains("999999"), "Vision selectable line recognition revealed redacted text")

        // 3. End-to-end SelectionView + CaptureCoordinator interaction.
        var settings = UserSettings()
        settings.captureMagnifier = false
        settings.captureWindowDetection = false
        var copiedTexts: [String] = []
        var completedActions: [CaptureAction] = []
        var cancellations = 0
        let coordinator = CaptureCoordinator(settings: settings)
        defer { coordinator.cancel() }
        coordinator.onCopySelectedText = { copiedTexts.append($0); return true }
        coordinator.onFinish = { _, action, _ in completedActions.append(action) }
        coordinator.onCancel = { cancellations += 1 }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        coordinator.startFixture(image)
        guard let window = NSApp.windows.compactMap({ $0 as? CaptureWindow }).first(where: { !existing.contains(ObjectIdentifier($0)) }),
              let view = window.contentView as? SelectionView else {
            throw failure("Missing capture text selection fixture window")
        }

        // Select a region containing both lines and an empty margin at the bottom.
        let region = CGRect(x: (view.bounds.width * 0.04).rounded(), y: (view.bounds.height * 0.04).rounded(),
                            width: (view.bounds.width * 0.72).rounded(), height: (view.bounds.height * 0.72).rounded())
        try drag(view, from: region.origin, to: CGPoint(x: region.maxX, y: region.maxY))
        try require(view.selection == region, "Initial selection drag failed")

        // Wait for automatic background OCR to populate selectable lines.
        try waitUntil(timeout: 5.0) { !view.textSelection.isScanning && view.textSelection.hasRecognizedText }
        guard let imageRect = view.textSelectionImageRect,
              let helloLineIndex = view.textSelection.lines.firstIndex(where: { $0.text.contains("Hello") && $0.text.contains("World") }),
              let secondLineIndex = view.textSelection.lines.firstIndex(where: { $0.text.contains("48271359") }) else {
            throw failure("Automatic background OCR did not find expected text lines: \(view.textSelection.lines.map(\.text))")
        }
        let helloLine = view.textSelection.lines[helloLineIndex]
        let secondLine = view.textSelection.lines[secondLineIndex]

        // Baseline cropped image before any text selection.
        guard let cropBefore = view.croppedImage()?.dataProvider?.data as Data? else {
            throw failure("Missing baseline cropped image")
        }

        // Drag-select "Hello" on line 1 without moving the selection rectangle.
        guard let helloRange = helloLine.text.range(of: "Hello"),
              let worldRange = helloLine.text.range(of: "World") else {
            throw failure("Could not locate Hello/World in recognized line: \(helloLine.text)")
        }
        let hStart = helloLine.text.distance(from: helloLine.text.startIndex, to: helloRange.lowerBound)
        let hEnd = helloLine.text.distance(from: helloLine.text.startIndex, to: helloRange.upperBound) - 1
        let wStart = helloLine.text.distance(from: helloLine.text.startIndex, to: worldRange.lowerBound)
        let wEnd = helloLine.text.distance(from: helloLine.text.startIndex, to: worldRange.upperBound) - 1
        let startPoint = pointIn(rect: helloLine.characterRects[hStart], imageRect: imageRect, xFraction: 0.15)
        let endPoint = pointIn(rect: helloLine.characterRects[hEnd], imageRect: imageRect, xFraction: 0.85)
        try drag(view, from: startPoint, to: endPoint)
        try require(view.selection == region && view.hasTextSelection && view.textSelection.selectedText == "Hello",
                    "Mouse drag on text did not select expected substring; got '\(view.textSelection.selectedText)'")
        try require(!view.textSelection.highlightRects(in: imageRect).isEmpty && view.feedback == "已选文字 · ⌘C 或右键复制",
                    "Text selection did not produce highlight geometry or feedback")

        // Shift-click extends the current selection through "World".
        let worldEnd = pointIn(rect: helloLine.characterRects[wEnd], imageRect: imageRect, xFraction: 0.85)
        try click(view, at: worldEnd, clickCount: 1, modifiers: .shift)
        try require(view.textSelection.selectedText == "Hello World",
                    "Shift-click did not extend text selection: '\(view.textSelection.selectedText)'")
        if let directory {
            saveHighlightPreview(view: view, region: region, to: directory.appendingPathComponent("capture-text-selection.png"))
        }

        // Drag-select "World" for exact copy verification.
        let worldStart = pointIn(rect: helloLine.characterRects[wStart], imageRect: imageRect, xFraction: 0.15)
        try drag(view, from: worldStart, to: worldEnd)
        try require(view.textSelection.selectedText == "World", "Could not re-select World; got '\(view.textSelection.selectedText)'")

        // Exported crop must never bake selection highlights into the screenshot pixels.
        guard let cropDuringSelection = view.croppedImage()?.dataProvider?.data as Data? else {
            throw failure("Missing cropped image during text selection")
        }
        try require(cropBefore == cropDuringSelection, "Text selection highlight leaked into exported screenshot pixels")

        // ⌘C copies selected text and keeps the capture open.
        try require(coordinator.handleKeyDown(try keyEvent("c", modifiers: .command, in: window)) == nil,
                    "⌘C did not intercept selected text copy")
        try require(copiedTexts == ["World"] && completedActions.isEmpty && window.isVisible && view.feedback == "已复制选中文字",
                    "⌘C with selected text did not copy text in place: copied=\(copiedTexts), completed=\(completedActions)")

        // Backward cross-line drag selects across lines in reading order.
        let line2End = pointIn(rect: secondLine.characterRects.last!, imageRect: imageRect, xFraction: 0.9)
        let line1Start = pointIn(rect: helloLine.characterRects.first!, imageRect: imageRect, xFraction: 0.1)
        try drag(view, from: line2End, to: line1Start)
        try require(view.textSelection.selectedText.contains("Hello") && view.textSelection.selectedText.contains("48271359") &&
                    view.textSelection.selectedText.contains("\n"),
                    "Backward cross-line drag did not capture both lines: '\(view.textSelection.selectedText)'")

        // Double-click on a word selects it without completing capture; triple-click selects the line.
        let wordCenter = pointIn(rect: helloLine.characterRects[wStart + 2], imageRect: imageRect, xFraction: 0.5)
        try click(view, at: wordCenter, clickCount: 2)
        try require(completedActions.isEmpty && view.textSelection.selectedText == "World",
                    "Double-click on text completed capture or selected wrong word: '\(view.textSelection.selectedText)'")
        try click(view, at: wordCenter, clickCount: 3)
        try require(completedActions.isEmpty && view.textSelection.selectedText == helloLine.text,
                    "Triple-click did not select the full line: '\(view.textSelection.selectedText)'")

        // Context menu with active selection copies selected text.
        guard let selectedMenu = view.menu(for: try mouseEvent(.rightMouseDown, at: wordCenter, in: view)),
              let copyItem = selectedMenu.item(withTitle: "复制选中文字"),
              let copyAction = copyItem.action,
              NSApp.sendAction(copyAction, to: copyItem.target, from: copyItem) else {
            throw failure("Missing or broken right-click copy menu for selected text")
        }
        try require(copiedTexts.last == helloLine.text, "Right-click copy menu copied wrong text: \(copiedTexts)")

        // First Esc clears text selection without closing capture; ⌘A selects all again.
        try require(coordinator.handleKeyDown(try escapeEvent(in: window, timestamp: 100)) == nil &&
                    !view.hasTextSelection && cancellations == 0 && window.isVisible,
                    "First Esc did not clear text selection in place")
        // Context menu on a text line without selection copies that line; blank space returns nil.
        guard let lineMenu = view.menu(for: try mouseEvent(.rightMouseDown, at: wordCenter, in: view)),
              let copyLineItem = lineMenu.item(withTitle: "复制此行文字"),
              let copyLineAction = copyLineItem.action,
              NSApp.sendAction(copyLineAction, to: copyLineItem.target, from: copyLineItem) else {
            throw failure("Missing right-click single-line copy menu")
        }
        try require(copiedTexts.last == helloLine.text, "Single-line context menu copied wrong text")

        let blankPoint = CGPoint(x: region.minX + 30, y: region.maxY - 24)
        try require(!view.textSelection.isOverText(at: blankPoint, in: imageRect), "Expected blank margin inside selection")
        try require(view.menu(for: try mouseEvent(.rightMouseDown, at: blankPoint, in: view)) == nil,
                    "Blank space unexpectedly opened text selection menu")

        // ⌘A selects all recognized text; switching tools clears highlight and restores cleanly.
        try require(coordinator.handleKeyDown(try keyEvent("a", modifiers: .command, in: window)) == nil &&
                    view.hasTextSelection && view.textSelection.selectedText.contains("48271359"),
                    "⌘A did not select all recognized text")
        view.document.tool = .pen
        try require(!view.hasTextSelection, "Switching away from Select tool kept text selection active")
        view.document.tool = .select
        view.textSelection.clearSelection()

        // Dragging on blank space inside selection still moves the selection box.
        try drag(view, from: blankPoint, to: CGPoint(x: blankPoint.x + 25, y: blankPoint.y + 15))
        try require(view.selection == region.offsetBy(dx: 25, dy: 15),
                    "Dragging on blank space failed to move selection: \(view.selection)")
        // Wait for re-scan after moving selection, then verify redaction invalidates & hides masked text.
        try waitUntil(timeout: 5.0) { !view.textSelection.isScanning && view.textSelection.hasRecognizedText }
        if let updatedImageRect = view.textSelectionImageRect,
           let orderLine = view.textSelection.lines.first(where: { $0.text.contains("48271359") }) {
            let lineViewRect = CGRect(
                x: updatedImageRect.minX + orderLine.normalizedRect.minX * updatedImageRect.width,
                y: updatedImageRect.minY + orderLine.normalizedRect.minY * updatedImageRect.height,
                width: orderLine.normalizedRect.width * updatedImageRect.width,
                height: orderLine.normalizedRect.height * updatedImageRect.height
            ).insetBy(dx: -8, dy: -6)
            let inverse = view.assetToView.inverted()
            let maskRect = lineViewRect.applying(inverse)
            var mask = ImageMark(tool: .mosaic, points: [maskRect.origin, CGPoint(x: maskRect.maxX, y: maskRect.maxY)], color: .black, width: 1)
            mask.obscureShape = .rectangle
            mask.obscureStyle = .solid
            view.document.append(mask)
            try require(!view.textSelection.hasRecognizedText, "Document mutation did not immediately invalidate stale text selection")
            view.onChange?()
            try waitUntil(timeout: 5.0) { !view.textSelection.isScanning && view.textSelection.hasRecognizedText }
            try require(!view.textSelection.allText.contains("48271359"),
                        "Re-recognized text selection revealed redacted line: \(view.textSelection.allText)")
        }

        // Without active text selection, ⌘C copies the screenshot image as before.
        try require(!view.hasTextSelection, "Expected empty text selection before image copy check")
        try require(coordinator.handleKeyDown(try keyEvent("c", modifiers: .command, in: window)) == nil &&
                    completedActions == [.copy] && !window.isVisible,
                    "⌘C without text selection did not copy the screenshot image")

        // Second Esc check on a fresh fixture: first clears selection, second cancels capture.
        let escCoordinator = CaptureCoordinator(settings: settings)
        defer { escCoordinator.cancel() }
        var escCancels = 0
        escCoordinator.onCancel = { escCancels += 1 }
        let existingEsc = Set(NSApp.windows.map(ObjectIdentifier.init))
        escCoordinator.startFixture(image)
        guard let escWindow = NSApp.windows.compactMap({ $0 as? CaptureWindow }).first(where: { !existingEsc.contains(ObjectIdentifier($0)) }),
              let escView = escWindow.contentView as? SelectionView else {
            throw failure("Missing Esc fixture window")
        }
        escView.selection = region
        escView.onChange?()
        try waitUntil(timeout: 5.0) { !escView.textSelection.isScanning && escView.textSelection.hasRecognizedText }
        try require(escView.selectAllRecognizedText() && escView.hasTextSelection, "Could not select text for Esc check")
        try require(escCoordinator.handleKeyDown(try escapeEvent(in: escWindow, timestamp: 200)) == nil &&
                    !escView.hasTextSelection && escCancels == 0 && escWindow.isVisible,
                    "First Esc did not clear text selection")
        try require(escCoordinator.handleKeyDown(try escapeEvent(in: escWindow, timestamp: 201)) == nil &&
                    escCancels == 1 && !escWindow.isVisible,
                    "Second Esc did not close capture after clearing text selection")

        return [
            "readingOrderAndWhitespaceBoxes": "passed",
            "visionSelectableLinesAndRedaction": "passed",
            "autoBackgroundScanOnSelection": "passed",
            "dragDoubleClickTripleClickAndBackwardCrossLine": "passed",
            "commandCCopiesTextInPlaceAndKeepsCaptureOpen": "passed",
            "commandCWithoutSelectionCopiesScreenshot": "passed",
            "commandASelectAllAndContextMenus": "passed",
            "twoLevelEscape": "passed",
            "blankSpaceMovesSelection": "passed",
            "exportNeverBakesHighlight": "passed",
            "redactionInvalidatesAndHidesText": "passed"
        ]
    }

    private static func makeTextFixture(size: CGSize) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Could not create text selection fixture context")
        }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28, weight: .medium), .foregroundColor: NSColor.black]
        ("截图选字 Hello World" as NSString).draw(at: CGPoint(x: 90, y: size.height - 130), withAttributes: attrs)
        ("订单编号 48271359" as NSString).draw(at: CGPoint(x: 90, y: size.height - 200), withAttributes: attrs)
        ("Secret 999999" as NSString).draw(at: CGPoint(x: 90, y: size.height - 270), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        // Solid redaction covering line 3 so OCR must never expose it.
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 80, y: size.height - 285, width: 320, height: 48))
        guard let image = context.makeImage() else { throw failure("Could not build text selection fixture image") }
        return image
    }

    private static func uniformRects(count: Int, in lineRect: CGRect) -> [CGRect] {
        let w = lineRect.width / CGFloat(max(1, count))
        return (0..<count).map { CGRect(x: lineRect.minX + CGFloat($0) * w, y: lineRect.minY, width: w, height: lineRect.height) }
    }

    private static func pointIn(rect: CGRect, imageRect: CGRect, xFraction: CGFloat) -> CGPoint {
        CGPoint(x: imageRect.minX + (rect.minX + rect.width * xFraction) * imageRect.width,
                y: imageRect.minY + rect.midY * imageRect.height)
    }

    private static func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1,
                                   modifiers: NSEvent.ModifierFlags = [], in view: SelectionView) throws -> NSEvent {
        guard let window = view.window,
              let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: clickCount,
                                             pressure: type == .leftMouseUp ? 0 : 1) else {
            throw failure("Could not create local mouse event")
        }
        return event
    }

    private static func drag(_ view: SelectionView, from start: CGPoint, to end: CGPoint) throws {
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, in: view))
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: view))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: view))
    }

    private static func click(_ view: SelectionView, at point: CGPoint, clickCount: Int,
                              modifiers: NSEvent.ModifierFlags = []) throws {
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, clickCount: clickCount, modifiers: modifiers, in: view))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: point, clickCount: clickCount, modifiers: modifiers, in: view))
    }

    private static func keyEvent(_ key: String, modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: key, charactersIgnoringModifiers: key,
                                           isARepeat: false, keyCode: 0) else {
            throw failure("Could not create key event for \(key)")
        }
        return event
    }

    private static func escapeEvent(in window: NSWindow, timestamp: TimeInterval) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
                                           characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                           isARepeat: false, keyCode: 53) else {
            throw failure("Could not create Esc event")
        }
        return event
    }

    private static func waitUntil(timeout: TimeInterval, condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { throw failure("Timed out waiting for text selection recognition") }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private static func saveHighlightPreview(view: SelectionView, region: CGRect, to url: URL) {
        let previewRect = region.insetBy(dx: -24, dy: -36).intersection(view.bounds).integral
        guard !previewRect.isEmpty,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: previewRect) else { return }
        view.cacheDisplay(in: previewRect, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.capture-text-selection", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
