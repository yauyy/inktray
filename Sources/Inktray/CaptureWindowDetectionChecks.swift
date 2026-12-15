import AppKit
import InktrayCore

/// Window detection with an injected window list and local view events.
/// The real WindowServer list is covered by `verifyReal`.
@MainActor enum CaptureWindowDetectionChecks {
    static func run(directory: URL) throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        let previousKey = NSApp.keyWindow
        defer { if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) } }
        var settings = UserSettings(); settings.captureMagnifier = false
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        func global(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX + screen.frame.minX, y: r.minY + primaryHeight - screen.frame.maxY, width: r.width, height: r.height)
        }
        let back = CGRect(x: 200, y: 150, width: 500, height: 300)
        let front = CGRect(x: 300, y: 200, width: 200, height: 150)
        let partial = CGRect(x: -100, y: 520, width: 300, height: 100)
        let list = [CaptureWindowInfo(bounds: global(front), owner: "Front"),
                    CaptureWindowInfo(bounds: global(back), owner: "Back"),
                    CaptureWindowInfo(bounds: global(partial), owner: "Partial"),
                    CaptureWindowInfo(bounds: global(CGRect(x: 900, y: 100, width: 5, height: 5)), owner: "Tiny")]

        // Ready surface: hover, click, click with jitter, drag, desktop click.
        final class Counter { var value = 0 }
        func session(enabled: Bool = true, calls: Counter? = nil) throws -> (CaptureCoordinator, SelectionView) {
            var local = settings; local.captureWindowDetection = enabled
            let coordinator = CaptureCoordinator(settings: local, windowSource: { calls?.value += 1; return list })
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            coordinator.startFixture(try fixture(screen))
            guard let view = newView(after: existing) else { throw failure("Missing fixture surface") }
            if enabled { try waitUntil { !view.detectedWindows.isEmpty } }
            return (coordinator, view)
        }

        let (hoverSession, view) = try session()
        defer { hoverSession.cancel() }
        try require(view.detectedWindows.map(\.rect) == [front, back, CGRect(x: 0, y: 520, width: 200, height: 100)],
                    "Window list order, conversion or clipping is wrong: \(view.detectedWindows.map(\.rect))")
        try move(view, to: CGPoint(x: 400, y: 260))
        try require(view.highlightedWindow?.rect == front, "Hover did not pick the front window")
        // Visual record of the hover state (generated fixture, not a desktop capture).
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("capture-window-highlight.png"))
        }
        try move(view, to: CGPoint(x: 230, y: 420))
        try require(view.highlightedWindow?.rect == back, "Hover did not fall through to the back window")
        try move(view, to: CGPoint(x: 1000, y: 700))
        try require(view.highlightedWindow == nil, "Desktop hover highlighted a window")
        try click(view, at: CGPoint(x: 1000, y: 700))
        try require(view.selection.isEmpty && chrome(view).isEmpty, "Desktop click created a selection")
        try click(view, at: CGPoint(x: 400, y: 260), jitter: CGPoint(x: 3, y: -2))
        try require(view.selection == front, "Click with small jitter did not select the front window")
        try require(chrome(view).contains { $0.identifier?.rawValue == "capture-toolbar" }, "Window selection did not show the toolbar")
        try require(view.highlightedWindow == nil, "Highlight remained after a selection exists")

        // A screen-parameters notification without a real display change (menu
        // bar, Dock, work area) must not cancel an open capture.
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        try require(hoverSession.currentSelectionView === view && view.window?.isVisible == true && view.selection == front,
                    "An unchanged display layout notification canceled the capture")


        let (dragSession, dragView) = try session()
        defer { dragSession.cancel() }
        let start = CGPoint(x: 250, y: 180)
        dragView.mouseDown(with: try event(.leftMouseDown, at: start, in: dragView))
        dragView.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: 252, y: 181), in: dragView))
        try require(dragView.selection.isEmpty, "Movement inside the click slop started a region")
        dragView.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: 290, y: 230), in: dragView))
        dragView.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: 290, y: 230), in: dragView))
        try require(dragView.selection == CGRect(x: 250, y: 180, width: 40, height: 50),
                    "Drag from a window did not keep the original press point: \(dragView.selection)")

        // Disabled setting: no window query, no highlight, clicks stay inert.
        let calls = Counter()
        let (offSession, offView) = try session(enabled: false, calls: calls)
        defer { offSession.cancel() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try click(offView, at: CGPoint(x: 400, y: 260))
        try require(calls.value == 0 && offView.detectedWindows.isEmpty && offView.selection.isEmpty,
                    "Disabled window detection still queried or selected windows")

        // Pending pixels: a window click is kept and the toolbar waits for pixels.
        let pending = CaptureCoordinator(settings: settings, windowSource: { list })
        defer { pending.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        try pending.prepare()
        guard let pendingView = newView(after: existing) else { throw failure("Missing pending surface") }
        try waitUntil { !pendingView.detectedWindows.isEmpty }
        let feedbackArea = CGRect(x: front.minX - 4, y: front.minY - 34, width: 200, height: 60)
        func pendingFeedbackImage() throws -> Data {
            guard let rep = pendingView.bitmapImageRepForCachingDisplay(in: feedbackArea) else {
                throw failure("Cannot inspect the pending capture surface")
            }
            pendingView.cacheDisplay(in: feedbackArea, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw failure("Cannot encode the pending capture surface")
            }
            return png
        }
        try move(pendingView, to: CGPoint(x: 40, y: 80))
        let clearSurface = try pendingFeedbackImage()
        try move(pendingView, to: CGPoint(x: 400, y: 260))
        try require(pendingView.highlightedWindow?.rect == front, "Pending surface did not track the hovered window")
        try require(try pendingFeedbackImage() == clearSurface, "Pending surface drew a highlight before capturing the background")
        try click(pendingView, at: CGPoint(x: 400, y: 260))
        try require(!pendingView.isImageReady && pendingView.selection == front && chrome(pendingView).isEmpty,
                    "Pending window click was lost or exposed the toolbar early")
        try require(try pendingFeedbackImage() == clearSurface, "Pending surface drew a selection before capturing the background")
        try require(pendingView.replaceInitialBackground(try fixture(screen)), "Pending pixels were rejected")
        try require(pendingView.selection == front && chrome(pendingView).contains { $0.identifier?.rawValue == "capture-toolbar" },
                    "Pixels arriving after a window click discarded it")

        // Side column switched off: no side or radius surfaces, nothing reserved for them.
        var noSide = settings; noSide.captureSideToolbar = false; noSide.captureWindowDetection = false
        let plain = CaptureCoordinator(settings: noSide, windowSource: { [] })
        defer { plain.cancel() }
        let existingPlain = Set(NSApp.windows.map(ObjectIdentifier.init))
        plain.startFixture(try fixture(screen))
        guard let plainView = newView(after: existingPlain) else { throw failure("Missing side-less surface") }
        plainView.selection = CGRect(x: 300, y: 200, width: 400, height: 60); plainView.onChange?()
        let roles = Set(chrome(plainView).compactMap { $0.identifier?.rawValue })
        try require(roles.contains("capture-toolbar") && !roles.contains("capture-side") && !roles.contains("capture-radius"),
                    "Disabled side toolbar is still shown: \(roles)")
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for selection in [CGRect(x: 300, y: 200, width: 400, height: 60), CGRect(x: 900, y: 600, width: 500, height: 40), CGRect(x: 20, y: 20, width: 80, height: 50)] {
            let frames = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, showsSide: false)
            try require(frames.toolbar == CaptureChromeLayout.toolbar(selection: selection, bounds: bounds, manualOrigin: nil) && !frames.options.intersects(frames.toolbar),
                        "Hidden side column still moved the toolbar for \(selection)")
        }

        // Square handles: eight squares on corners and edge midpoints; hit areas
        // and edge strips resize the matching edge; narrow edges drop the midpoint.
        plainView.selection = CGRect(x: 300, y: 200, width: 400, height: 260)
        let squares = plainView.handleRects
        try require(squares.count == 8 && squares.allSatisfy { $0?.size == CGSize(width: 8, height: 8) }
                    && squares[0]?.midX == 300 && squares[0]?.midY == 200 && squares[3]?.midX == 700 && squares[3]?.midY == 330,
                    "Selection handles are not eight 8 pt squares on corners and edge midpoints")
        try require(plainView.resizeHandle(at: CGPoint(x: 304, y: 203)) == 0 && plainView.resizeHandle(at: CGPoint(x: 500, y: 198)) == 1
                    && plainView.resizeHandle(at: CGPoint(x: 420, y: 202)) == 1 && plainView.resizeHandle(at: CGPoint(x: 702, y: 250)) == 3
                    && plainView.resizeHandle(at: CGPoint(x: 500, y: 330)) == nil,
                    "Handle or edge hit areas are wrong")
        plainView.mouseDown(with: try event(.leftMouseDown, at: CGPoint(x: 701, y: 461), in: plainView))
        plainView.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: 761, y: 501), in: plainView))
        plainView.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: 761, y: 501), in: plainView))
        try require(plainView.selection == CGRect(x: 300, y: 200, width: 460, height: 300), "Dragging the corner square did not resize diagonally: \(plainView.selection)")
        plainView.mouseDown(with: try event(.leftMouseDown, at: CGPoint(x: 299, y: 300), in: plainView))
        plainView.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: 259, y: 340), in: plainView))
        plainView.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: 259, y: 340), in: plainView))
        try require(plainView.selection == CGRect(x: 260, y: 200, width: 500, height: 300), "Dragging the left edge did not resize only horizontally: \(plainView.selection)")
        plainView.selection = CGRect(x: 300, y: 200, width: 20, height: 260)
        for skin in CaptureSkin.toolbarChoices {
            plain.updateToolbarSkin(skin)
            try require(plainView.handleRects[1] == nil && plainView.handleRects[5] == nil && plainView.handleRects[3] != nil,
                        "\(skin.rawValue) still crowds midpoint handles between the corners")
            try require(plainView.resizeHandle(at: CGPoint(x: 310, y: 206)) == nil &&
                        plainView.resizeHandle(at: CGPoint(x: 310, y: 202)) == 1,
                        "\(skin.rawValue) hidden midpoint blocked movement or disabled the edge")
        }
        plain.updateToolbarSkin(.glass)
        plainView.selection = CGRect(x: 300, y: 200, width: 400, height: 260)
        let glassTips = [CGPoint(x: 311, y: 200), CGPoint(x: 500, y: 192), CGPoint(x: 700, y: 211),
                         CGPoint(x: 708, y: 330), CGPoint(x: 689, y: 460), CGPoint(x: 500, y: 468),
                         CGPoint(x: 300, y: 449), CGPoint(x: 292, y: 330)]
        try require(plainView.handleRects.allSatisfy { $0?.width == 10 } &&
                    glassTips.enumerated().allSatisfy { plainView.resizeHandle(at: $0.element) == $0.offset } &&
                    plainView.resizeHandle(at: CGPoint(x: 311, y: 211)) == nil,
                    "Glass handles must cover their tips while leaving the interior movable")
        try click(plainView, at: glassTips[0], jitter: CGPoint(x: -20, y: -10))
        try require(plainView.selection == CGRect(x: 280, y: 190, width: 420, height: 270),
                    "Dragging a glass corner tip lost the pointer offset")
        plainView.selection = CGRect(x: 300, y: 200, width: 40, height: 40)
        try require(plainView.resizeHandle(at: CGPoint(x: 311, y: 200)) == 0 &&
                    plainView.resizeHandle(at: CGPoint(x: 314, y: 200)) == 1 &&
                    plainView.resizeHandle(at: CGPoint(x: 340, y: 229)) == 4,
                    "A glass midpoint took over a nearby corner tip")
        plainView.selection = CGRect(x: 0, y: 0, width: 20, height: 90)
        try require(plainView.handleRects[0]?.width == 5 && plainView.handleRects[1] == nil &&
                    plainView.resizeHandle(at: CGPoint(x: 6, y: 0)) == 0 && plainView.resizeHandle(at: CGPoint(x: 0, y: 45)) == 7,
                    "Glass handles overlap on a narrow selection at the screen edge")
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        try require(decoded.captureSelectionColor == "#2F80E7", "Selection color default is missing")

        return [
            "sideToolbarSwitchedOff": "passed",
            "squareHandlesHitAreasAndEdgeResize": "passed",
            "glassHandleTipsAndEdgeResize": "passed",
            "conversionOrderAndClipping": "passed",
            "hoverFrontmostAndFallthrough": "passed",
            "clickSelectsWindowWithinSlop": "passed",
            "dragBeyondSlopKeepsPressPoint": "passed",
            "desktopClickInert": "passed",
            "disabledSettingSkipsQuery": "passed",
            "pendingPixelsKeepWindowClick": "passed",
            "pendingSurfaceDoesNotDrawHoverOrSelection": "passed",
            "unchangedDisplayNotificationKeepsCapture": "passed",
            "method": "injected window list, generated fixtures, direct local NSEvent view handlers; not physical mouse acceptance"
        ]
    }

    /// Real WindowServer list: pins at known frames must be detected at their
    /// exact geometry and in front-to-back order; visible ordinary windows are
    /// selectable while the capture input surface is excluded.
    static func verifyReal() async throws -> [String: Any] {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("No display is available") }
        let store = PinnedImageStore()
        let ordinary = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let overlay = CaptureWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        ordinary.isReleasedWhenClosed = false
        overlay.isReleasedWhenClosed = false; overlay.level = .screenSaver
        defer { ordinary.close(); overlay.close(); store.closeAll() }
        let area = screen.visibleFrame
        let first = CGRect(x: area.midX - 200, y: area.midY - 80, width: 240, height: 160)
        let second = first.offsetBy(dx: 120, dy: -60)
        let back = store.pin(try solid(), at: first); back.panel.contentView?.displayIfNeeded()
        let frontPin = store.pin(try solid(), at: second); frontPin.panel.contentView?.displayIfNeeded()
        ordinary.setFrame(CGRect(x: area.minX + 40, y: area.minY + 40, width: 180, height: 120), display: false)
        ordinary.orderFront(nil)
        overlay.setFrame(CGRect(x: area.minX + 240, y: area.minY + 40, width: 170, height: 110), display: false)
        overlay.orderFront(nil)
        try await Task.sleep(for: .milliseconds(250))

        let started = DispatchTime.now().uptimeNanoseconds
        let list = await CaptureWindowList.current()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        func expected(_ frame: CGRect) -> CGRect { CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height) }
        func index(of frame: CGRect) -> Int? {
            let target = expected(frame)
            return list.firstIndex { abs($0.bounds.minX - target.minX) < 1 && abs($0.bounds.minY - target.minY) < 1 && abs($0.bounds.width - target.width) < 1 && abs($0.bounds.height - target.height) < 1 }
        }
        guard let backIndex = index(of: back.panel.frame), let frontIndex = index(of: frontPin.panel.frame) else {
            throw failure("Pins were not found at their real geometry")
        }
        try require(frontIndex < backIndex, "Window list is not ordered front to back")
        try require(index(of: ordinary.frame) != nil, "A visible InkTray application window was missing from selection")
        try require(index(of: overlay.frame) == nil, "The capture input surface was offered for window selection")
        let rects = list.map(\.bounds)
        let overlap = expected(back.panel.frame).intersection(expected(frontPin.panel.frame))
        try require(CaptureGeometry.frontmostIndex(at: CGPoint(x: overlap.midX, y: overlap.midY), in: rects) == frontIndex,
                    "Hit test in the overlap did not choose the front pin")
        // The converted view rectangle matches the pin as drawn on its display.
        let view = CaptureGeometry.viewRect(ofGlobalWindow: list[frontIndex].bounds, screenFrame: screen.frame, primaryHeight: primaryHeight)
        let drawn = CGRect(x: frontPin.panel.frame.minX - screen.frame.minX, y: screen.frame.maxY - frontPin.panel.frame.maxY,
                           width: frontPin.panel.frame.width, height: frontPin.panel.frame.height)
        try require(abs(view.minX - drawn.minX) < 1 && abs(view.minY - drawn.minY) < 1, "View conversion disagrees with AppKit geometry")
        return [
            "realWindowListQueryMs": (elapsed * 10).rounded() / 10,
            "windowsOffered": list.count,
            "pinsAtRealGeometry": "passed",
            "frontToBackOrder": "passed",
            "visibleInktrayWindowSelectable": "passed",
            "captureOverlayNotSelectable": "passed",
            "overlapHitTest": "passed",
            "viewConversionMatchesAppKit": "passed",
            "method": "real CGWindowListCopyWindowInfo with InkTray pins; geometry only, no screen pixels saved"
        ]
    }

    private static func waitUntil(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            guard Date() < deadline else { throw failure("Timed out waiting for the window list") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
    private static func newView(after existing: Set<ObjectIdentifier>) -> SelectionView? {
        NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.contentView is SelectionView && ($0.contentView as? SelectionView)?.screen == NSScreen.main }?.contentView as? SelectionView
    }
    private static func chrome(_ view: SelectionView) -> [NSView] {
        view.subviews.filter { !$0.isHidden && $0.identifier?.rawValue.hasPrefix("capture-") == true }
    }
    private static func fixture(_ screen: NSScreen) throws -> CGImage {
        let w = Int(screen.frame.width * screen.backingScaleFactor), h = Int(screen.frame.height * screen.backingScaleFactor)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Fixture context failed") }
        c.setFillColor(NSColor.white.cgColor); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = c.makeImage() else { throw failure("Fixture image failed") }
        return image
    }
    private static func solid() throws -> CGImage {
        guard let c = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Pin context failed") }
        c.setFillColor(NSColor.systemTeal.cgColor); c.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        guard let image = c.makeImage() else { throw failure("Pin image failed") }
        return image
    }
    private static func event(_ type: NSEvent.EventType, at point: CGPoint, in view: SelectionView) throws -> NSEvent {
        guard let window = view.window,
              let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp || type == .mouseMoved ? 0 : 1) else { throw failure("Local mouse event failed") }
        return event
    }
    private static func move(_ view: SelectionView, to point: CGPoint) throws { view.mouseMoved(with: try event(.mouseMoved, at: point, in: view)) }
    private static func click(_ view: SelectionView, at point: CGPoint, jitter: CGPoint = .zero) throws {
        view.mouseDown(with: try event(.leftMouseDown, at: point, in: view))
        let end = CGPoint(x: point.x + jitter.x, y: point.y + jitter.y)
        if jitter != .zero { view.mouseDragged(with: try event(.leftMouseDragged, at: end, in: view)) }
        view.mouseUp(with: try event(.leftMouseUp, at: end, in: view))
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.window-detection", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
