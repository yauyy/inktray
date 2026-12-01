import AppKit

/// Uses generated pixels and in-process AppKit events. The events are never posted.
@MainActor enum CaptureEscapeChecks {
    static func run() throws -> [String: String] {
        let previousKey = NSApp.keyWindow
        defer { if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) } }
        let image = try makeImage()

        for selected in [false, true] {
            let fixture = try Fixture(image: image, selected: selected)
            defer { fixture.coordinator.cancel() }
            let event = try escape(in: fixture.window)
            try require(fixture.coordinator.handleKeyDown(event) == nil && fixture.cancellations == 1 &&
                        !fixture.window.isVisible, "Esc did not close the screenshot with selection: \(selected)")
        }

        let eyedropper = try Fixture(image: image, selected: true)
        defer { eyedropper.coordinator.cancel() }
        eyedropper.view.setColorPicking(true)
        try require(eyedropper.view.presentation.isColorPicking, "The screenshot eyedropper did not start")
        let eyedropperEscape = try escape(in: eyedropper.window)
        try require(eyedropper.coordinator.handleKeyDown(eyedropperEscape) == nil &&
                    eyedropper.cancellations == 1 && !eyedropper.window.isVisible,
                    "Esc did not close a screenshot with active color picking")

        let radius = try Fixture(image: image, selected: true)
        defer { radius.coordinator.cancel() }
        radius.view.presentation.isRadiusPopoverPresented = true
        let radiusEscape = try escape(in: radius.window)
        try require(radius.coordinator.handleKeyDown(radiusEscape) == nil &&
                    !radius.view.presentation.isRadiusPopoverPresented && radius.cancellations == 0,
                    "The first Esc did not close just the radius control")
        _ = radius.coordinator.handleKeyDown(try escape(in: radius.window, timestamp: radiusEscape.timestamp))
        _ = radius.coordinator.handleKeyDown(try escape(in: radius.window, isRepeat: true,
                                                       timestamp: radiusEscape.timestamp + 0.1))
        try require(radius.cancellations == 0 && radius.window.isVisible,
                    "A duplicate or repeated Esc cancelled the screenshot after closing the radius control")
        let secondEscape = try escape(in: radius.window, timestamp: radiusEscape.timestamp + 0.2)
        try require(radius.coordinator.handleKeyDown(secondEscape) == nil && radius.cancellations == 1,
                    "A later independent Esc did not close the screenshot")

        let unfocused = try Fixture(image: image, selected: true)
        defer { unfocused.coordinator.cancel() }
        let other = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 80),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let otherText = NSTextView(frame: other.contentView?.bounds ?? .zero)
        other.contentView = otherText
        try require(other.makeFirstResponder(otherText), "Could not focus text in the unrelated window")
        let otherEscape = try escape(in: other)
        try require(otherEscape.window === other && other.firstResponder === otherText,
                    "Could not target the unrelated text window")
        try require(unfocused.coordinator.handleKeyDown(otherEscape) == nil && unfocused.cancellations == 1,
                    "An unrelated text field prevented Esc from closing the active screenshot")
        try require(unfocused.coordinator.handleKeyDown(otherEscape) === otherEscape && unfocused.cancellations == 1,
                    "A closed screenshot intercepted an unrelated text window's Esc")

        let text = try Fixture(image: image, selected: true)
        defer { text.coordinator.cancel() }
        text.view.document.tool = .text
        let point = CGPoint(x: text.view.selection.midX, y: text.view.selection.midY)
        let location = text.view.convert(point, to: nil)
        guard let mouse = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: text.window.windowNumber, context: nil,
                                              eventNumber: 1, clickCount: 1, pressure: 1) else {
            throw failure("Could not make an inline text mouse event")
        }
        text.view.mouseDown(with: mouse)
        guard let editor = text.window.firstResponder as? NSTextView else {
            throw failure("The real annotation text editor did not receive focus")
        }
        editor.string = "Draft"
        let textEscape = try escape(in: text.window)
        try require(text.coordinator.handleKeyDown(textEscape) === textEscape && text.cancellations == 0,
                    "The capture intercepted Esc before its inline editor")
        editor.keyDown(with: textEscape)
        try require(editor.window == nil && text.view.document.marks.isEmpty && text.cancellations == 0 &&
                    text.window.firstResponder === text.view, "The editor did not discard its draft and return focus")
        text.view.cancelOperation(nil)
        try require(text.cancellations == 1 && !text.window.isVisible,
                    "The canvas's native cancel operation did not close the screenshot")

        return ["escapeWithOrWithoutSelection": "passed", "escapeDuringColorPicking": "passed",
                "radiusConsumesOnePhysicalEscape": "passed", "unrelatedTextDoesNotSwallowEscape": "passed",
                "inlineEditorOwnsEscape": "passed", "canvasCancelOperation": "passed"]
    }

    @MainActor private final class Fixture {
        let coordinator: CaptureCoordinator
        let window: CaptureWindow
        let view: SelectionView
        private(set) var cancellations = 0

        init(image: CGImage, selected: Bool) throws {
            var settings = UserSettings()
            settings.captureWindowDetection = false
            settings.captureMagnifier = false
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            let coordinator = CaptureCoordinator(settings: settings)
            coordinator.startFixture(image)
            guard let window = NSApp.windows.compactMap({ $0 as? CaptureWindow })
                .first(where: { !existing.contains(ObjectIdentifier($0)) }),
                  let view = window.contentView as? SelectionView else {
                coordinator.cancel()
                throw CaptureEscapeChecks.failure("Could not create the fixture screenshot window")
            }
            self.coordinator = coordinator; self.window = window; self.view = view
            coordinator.onCancel = { [weak self] in self?.cancellations += 1 }
            if selected {
                view.selection = CGRect(x: 100, y: 100, width: 240, height: 180)
                view.onChange?()
            }
        }
    }

    private static func escape(in window: NSWindow, isRepeat: Bool = false,
                               timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
                                           characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                           isARepeat: isRepeat, keyCode: 53) else {
            throw failure("Could not make an Esc event")
        }
        return event
    }

    private static func makeImage() throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Could not create the generated capture pixels")
        }
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { throw failure("Could not create the fixture image") }
        return image
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.capture-escape", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
