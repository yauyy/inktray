import AppKit
import SwiftUI

/// Generated selection surfaces only; no desktop capture or global input.
@MainActor enum CaptureMediaChecks {
    static func run() throws -> [String: Any] {
        let leftDisplay = CaptureMediaRegion(displayID: 1, screenFrame: CGRect(x: -1440, y: 100, width: 1440, height: 900),
                                            rect: CGRect(x: -1340, y: 500, width: 320, height: 240), scale: 2)
        try require(leftDisplay.sourceRect == CGRect(x: 100, y: 260, width: 320, height: 240) &&
                    leftDisplay.pixelSize == CGSize(width: 640, height: 480), "Display-local ROI conversion or Retina size changed")
        for size in [CGSize(width: 600, height: 2000), CGSize(width: 4000, height: 300)] {
            let fitted = leftDisplay.resultFrame(pixelSize: size, visibleFrame: leftDisplay.screenFrame)
            try require(leftDisplay.screenFrame.insetBy(dx: 8, dy: 8).contains(fitted) &&
                        abs(fitted.width / fitted.height - size.width / size.height) < 0.00001,
                        "Long-image pin frame stretched the output or escaped the display")
        }
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        var settings = UserSettings(); settings.captureWindowDetection = false; settings.captureMagnifier = false
        let start = CGPoint(x: 90, y: 100), end = CGPoint(x: 330, y: 270)
        for action in [CaptureAction.scrollCapture, .recording] {
            for pixelsArriveAfterRelease in [false, true] {
                let coordinator = CaptureCoordinator(settings: settings, primaryAction: action)
                defer { coordinator.cancel() }
                let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                try coordinator.prepare()
                guard let view = NSApp.windows.compactMap({ window -> SelectionView? in
                    guard !before.contains(ObjectIdentifier(window)), let view = window.contentView as? SelectionView,
                          view.screen === screen else { return nil }
                    return view
                }).first else { throw failure("Missing generated selection surface") }
                var completions = 0
                coordinator.onFinish = { image, completed, frame in
                    if completed == action && image.image.width > 2 && frame.width > 2 { completions += 1 }
                }
                view.mouseDown(with: try event(.leftMouseDown, at: start, in: view))
                view.mouseDragged(with: try event(.leftMouseDragged, at: end, in: view))
                if !pixelsArriveAfterRelease {
                    try require(view.replaceInitialBackground(try fixture(view)), "Initial pixels rejected")
                    try require(completions == 0, "Media mode began before the mouse was released")
                }
                view.mouseUp(with: try event(.leftMouseUp, at: end, in: view))
                if pixelsArriveAfterRelease {
                    try require(completions == 0, "Media mode used placeholder pixels")
                    try require(view.replaceInitialBackground(try fixture(view)), "Late initial pixels rejected")
                }
                try require(completions == 1 && coordinator.currentSelectionView == nil, "Media selection did not hand off exactly once")
                view.onSelectionCommitted?(); view.onChange?()
                try require(completions == 1, "A stale selection callback restarted media capture")
            }
        }
        for action in [CaptureAction.scrollCapture, .recording] {
            try checkAnnotationHandoff(to: action, settings: settings, screen: screen, start: start, end: end)
        }
        return ["negativeOriginAndRetinaROI": "passed", "longResultPinAspectRatio": "passed", "mediaHandoffAfterRelease": "passed",
                "existingAnnotationHandoff": "passed", "recordingMaskHandoff": "passed",
                "latePixelsHandoffOnce": "passed", "staleCallbacksIgnored": "passed", "normalSelectionRetained": "passed",
                "source": "generated pixels and local view events; not real capture or multi-display testing"]
    }

    private static func checkAnnotationHandoff(to destination: CaptureAction, settings: UserSettings, screen: NSScreen,
                                              start: CGPoint, end: CGPoint) throws {
        let normal = CaptureCoordinator(settings: settings)
        defer { normal.cancel() }
        normal.startFixture(try solid(width: Int(screen.frame.width), height: Int(screen.frame.height)))
        // A regular capture still waits for a toolbar operation after selection.
        let normalView = NSApp.windows.compactMap { $0.contentView as? SelectionView }.first { $0.screen === screen }
        var normalCompletions = 0; normal.onFinish = { _, _, _ in normalCompletions += 1 }
        if let normalView {
            normalView.mouseDown(with: try event(.leftMouseDown, at: start, in: normalView))
            normalView.mouseDragged(with: try event(.leftMouseDragged, at: end, in: normalView))
            normalView.mouseUp(with: try event(.leftMouseUp, at: end, in: normalView))
        } else { throw failure("Missing normal capture surface") }
        try require(normalCompletions == 0 && normal.currentSelectionView != nil, "Normal screenshot selection started a live mode")
        guard let view = normal.currentSelectionView,
              let host = view.subviews.compactMap({ $0 as? NSHostingView<CaptureToolbarView> }).first else {
            throw failure("Normal screenshot toolbar unavailable")
        }
        let mask = ImageMark(tool: .mosaic, points: [CGPoint(x: 100, y: 120), CGPoint(x: 180, y: 190)],
                             color: .black, width: 10, obscureStyle: .solid)
        let crossing = ImageMark(tool: .mosaic, points: [CGPoint(x: 60, y: 210), CGPoint(x: 120, y: 245)],
                                 color: .black, width: 20, obscureStyle: .blur)
        view.document.append(mask)
        view.document.append(crossing)
        view.document.append(mask.translated(by: CGPoint(x: 250, y: 0)))
        var transferred: ImageDocument?
        normal.onFinish = { document, action, _ in if action == destination { transferred = document } }
        host.rootView.onAction(destination)
        let expected = [mask, crossing].map { $0.translated(by: CGPoint(x: -start.x, y: -start.y)) }
        try require(transferred?.marks.map(\.id) == expected.map(\.id) &&
                    transferred?.marks.map(\.points) == expected.map(\.points) && transferred?.canUndo == true,
                    "Switching to \(destination) lost mask order, clipping or region offsets")
    }
    private static func event(_ type: NSEvent.EventType, at point: CGPoint, in view: SelectionView) throws -> NSEvent {
        guard let window = view.window, let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw failure("Local selection event failed") }
        return event
    }
    private static func fixture(_ view: SelectionView) throws -> CGImage { try solid(width: view.image.width, height: view.image.height) }
    private static func solid(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Fixture context failed") }
        context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw failure("Fixture pixels failed") }; return image
    }
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.capture-media", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
