import AppKit
import ImageIO

/// Controlled fixture checks only. These do not verify physical keyboard focus,
/// contextual-menu interaction, screen-recording permission, or real capture placement.
@MainActor enum PinChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        tray.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Inktray check")
        defer { NSStatusBar.system.removeStatusItem(tray) }
        try require(ScreenCaptureService.captureWindowID(for: -1) == nil &&
                    ScreenCaptureService.captureWindowID(for: 0) == nil &&
                    ScreenCaptureService.captureWindowID(for: 1) == 1 &&
                    ScreenCaptureService.captureWindowID(for: Int(UInt32.max)) == UInt32.max &&
                    ScreenCaptureService.captureWindowID(for: Int(UInt32.max) + 1) == nil &&
                    ScreenCaptureService.captureWindowID(for: Int.max) == nil,
                    "WindowServer ID conversion accepts a sentinel, wraps, or rejects valid bounds")
        _ = ScreenCaptureService.excludedCaptureWindowIDs(in: NSApp.windows)
        let store = PinnedImageStore()
        defer { store.closeAll() }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let source = ImageDocument(image: try fixture(seed: 17))
        guard let snapshot = source.flattened() else { throw failure("Cannot flatten pin fixture") }
        let expectedA = try pixels(snapshot)
        let imageB = try fixture(seed: 193)
        let expectedB = try pixels(imageB)
        try require(expectedA != expectedB, "Pin fixtures must differ")

        // A scaled display frame deliberately differs from the source pixel size.
        // Display zoom, focus decoration and shadow must not affect copied/exported pixels.
        let first = store.pin(snapshot, at: CGRect(x: 48, y: 96, width: 158, height: 106))
        let second = store.pin(imageB, at: CGRect(x: 240, y: 96, width: 158, height: 106))
        try require(store.items.count == 2, "Two independent pins were not retained")
        source.append(ImageMark(tool: .redact, points: [.zero, CGPoint(x: 79, y: 53)], color: .black, width: 1))
        guard let edited = source.flattened() else { throw failure("Cannot edit pin fixture") }
        try require(try pixels(edited) != expectedA, "Fixture edit did not change source pixels")
        try require(try pixels(first.image) == expectedA, "Later source edits changed the pinned snapshot")
        try require(try pixels(second.image) == expectedB, "Second pin did not keep its own snapshot")

        for pin in [first, second] {
            let ordinaryControls: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            try require(pin.panel.styleMask.intersection(ordinaryControls).isEmpty, "Pin retains ordinary window chrome")
            try require(pin.panel.styleMask.contains(.nonactivatingPanel), "Pin is not a nonactivating panel")
            try require(pin.panel.canBecomeKey && !pin.panel.canBecomeMain, "Pin has incorrect key/main window policy")
            try require(pin.panel.contentRect(forFrameRect: pin.panel.frame) == pin.panel.frame, "Pin includes title-bar content insets")
        }
        first.show()
        first.panel.contentView?.displayIfNeeded()
        first.zoomIn()
        try checkScrollZoom(first: first, second: second)
        first.toggleShadow()
        try checkRecaptureWindowSelection(first: first, second: second)
        try require(first.copy(to: pasteboard), "Could not copy pin A to the isolated pasteboard")
        try require(try pixels(readImage(from: pasteboard, matching: first.image)) == expectedA, "Copied pin A was resized, decorated or replaced by pin B")
        try require(second.copy(to: pasteboard), "Could not copy pin B to the isolated pasteboard")
        try require(try pixels(readImage(from: pasteboard, matching: second.image)) == expectedB, "Copied pin B did not preserve its own pixels")
        // Copy A again after B to catch accidental reuse of the current/last image.
        try require(first.copy(to: pasteboard), "Could not recopy pin A")
        try require(try pixels(readImage(from: pasteboard, matching: first.image)) == expectedA, "Recopying pin A returned the last pin instead")

        for (name, pin, expected) in [("pin-a.png", first, expectedA), ("pin-b.png", second, expectedB)] {
            let url = directory.appendingPathComponent(name)
            try pin.write(to: url)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw failure("Could not decode exported \(name)")
            }
            try require(decoded.width == pin.image.width && decoded.height == pin.image.height, "PNG export changed original dimensions")
            try require(try pixels(decoded) == expected, "PNG export changed source pixels or included window decoration")
        }

        var recognized: [(Data, Bool)] = []
        store.onRecognize = { image, translate in
            if let data = try? pixels(image) { recognized.append((data, translate)) }
        }
        first.recognize(); second.translate()
        try require(recognized.count == 2 && recognized[0].0 == expectedA && !recognized[0].1 && recognized[1].0 == expectedB && recognized[1].1,
                    "Recognition callback used the wrong pin or translation mode")
        first.closeWithoutConfirmation()
        try require(store.items.count == 1 && store.items[second.id] === second, "Closing A removed B or retained A")
        try require(!first.panel.isVisible && second.panel.isVisible, "Closing A changed the wrong panel visibility")
        first.closeWithoutConfirmation()
        try require(store.items.count == 1, "Repeated close affected the remaining pin")
        store.closeAll()
        try require(store.items.isEmpty && !second.panel.isVisible, "Closing all pins left retained/visible items")

        // Drain Objective-C autoreleases before testing weak references. A closed
        // controller and its NSPanel must be released without creating another pin.
        for index in 0..<20 {
            weak var weakPin: PinnedImageController?
            weak var weakPanel: PinnedImagePanel?
            try autoreleasepool {
                let pin = store.pin(snapshot, at: CGRect(x: 48, y: 96, width: 158, height: 106))
                weakPin = pin; weakPanel = pin.panel
                pin.closeWithoutConfirmation()
                try require(store.items.isEmpty, "Close cycle \(index) left an item in the store")
            }
            try require(weakPin == nil && weakPanel == nil, "Close cycle \(index) retained its controller or panel")
        }
        return [
            "independentSnapshotsAfterSourceEdit": "passed",
            "isolatedPasteboardOriginalPixels": "passed",
            "pngOriginalPixelsWithoutWindowDecoration": "passed",
            "recognitionUsesSelectedPin": "passed",
            "borderlessNonactivatingPanelPolicy": "passed",
            "windowIDBoundsAndRealStatusItem": "passed",
            "recaptureExclusionOmitsAllPins": "passed",
            "recaptureExcludesOnlyOwnUIWindows": "passed",
            "recaptureSelectionPreservesPinState": "passed",
            "singleClosePreservesOtherPin": "passed",
            "closeAllClearsStore": "passed",
            "scrollWheelZoomPolicyAndAnchor": "passed",
            "weakControllerAndPanelReleaseCycles": 20,
            "physicalEscFocusAndContextMenu": "not executed: requires native UI interaction",
            "realRetinaAndMultipleDisplayPlacement": "not executed: requires real capture interaction"
        ]
    }

    private static func checkScrollZoom(first: PinnedImageController, second: PinnedImageController) throws {
        first.resetSize()
        let screen = first.panel.screen?.frame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let baseOrigin = CGPoint(x: screen.minX + 180, y: screen.minY + 180)
        first.panel.setFrameOrigin(baseOrigin)
        let initial = first.panel.frame

        // Unselected panel must not zoom when selection is required.
        if !second.panel.isKeyWindow {
            let secondBefore = second.panel.frame
            try require(!second.zoomByScroll(deltaY: 2, precise: false, directionInverted: false, requireSelected: true),
                        "Unselected pin zoomed on scroll wheel")
            try require(second.panel.frame == secondBefore, "Unselected pin frame changed on scroll wheel")
        }

        // Discrete scroll up zooms in and keeps the cursor anchor stationary.
        let anchor = CGPoint(x: initial.width * 0.25, y: initial.height * 0.75)
        let screenAnchor = CGPoint(x: initial.minX + anchor.x, y: initial.minY + anchor.y)
        try require(first.zoomByScroll(deltaY: 2, precise: false, directionInverted: false, anchorInWindow: anchor, requireSelected: false),
                    "Discrete scroll up did not zoom in")
        let enlarged = first.panel.frame
        try require(enlarged.width > initial.width && enlarged.height > initial.height, "Scroll up did not enlarge pin")
        let enlargedAnchor = CGPoint(x: enlarged.minX + enlarged.width * 0.25, y: enlarged.minY + enlarged.height * 0.75)
        try require(abs(enlargedAnchor.x - screenAnchor.x) < 1.5 && abs(enlargedAnchor.y - screenAnchor.y) < 1.5,
                    "Scroll zoom did not keep cursor anchor position")

        // Natural scrolling inverted: negative deltaY represents scrolling up (zoom in).
        let beforeInverted = first.panel.frame
        try require(first.zoomByScroll(deltaY: -1, precise: false, directionInverted: true, anchorInWindow: nil, requireSelected: false),
                    "Inverted scroll up did not zoom in")
        try require(first.panel.frame.width > beforeInverted.width, "Inverted scroll up did not enlarge pin")

        // Precise trackpad scroll down zooms out.
        let beforePrecise = first.panel.frame
        try require(first.zoomByScroll(deltaY: -40, precise: true, directionInverted: false, anchorInWindow: nil, requireSelected: false),
                    "Precise scroll down did not zoom out")
        try require(first.panel.frame.width < beforePrecise.width, "Precise scroll down did not shrink pin")

        // Locked pin ignores scroll wheel zoom.
        first.toggleLock()
        defer { if first.isLocked { first.toggleLock() } }
        let lockedFrame = first.panel.frame
        try require(!first.zoomByScroll(deltaY: 3, precise: false, directionInverted: false, anchorInWindow: nil, requireSelected: false),
                    "Locked pin zoomed on scroll wheel")
        try require(first.panel.frame == lockedFrame, "Locked pin frame changed on scroll wheel")
        first.toggleLock()

        // Bounds check: extreme zoom out / in clamps to [0.2, 4] (and screen limit).
        for _ in 0..<25 { first.zoomByScroll(deltaY: -6, precise: false, directionInverted: false, requireSelected: false) }
        try require(abs(first.panel.frame.width - first.originalSize.width * 0.2) < 1.5, "Scroll zoom did not clamp to minimum scale")
        for _ in 0..<40 { first.zoomByScroll(deltaY: 6, precise: false, directionInverted: false, requireSelected: false) }
        let maxExpected = min(4, screen.width / first.originalSize.width, screen.height / first.originalSize.height)
        try require(abs(first.panel.frame.width - first.originalSize.width * maxExpected) < 2.0, "Scroll zoom did not clamp to maximum scale")
        first.resetSize()

        // A wheel gesture delivers many small events. Reusing the rounded
        // NSWindow frame at each step gradually shifts the content under the cursor.
        first.panel.setFrameOrigin(baseOrigin)
        let start = first.panel.frame
        let pointer = CGPoint(x: start.minX + start.width * 0.37, y: start.minY + start.height * 0.58)
        for _ in 0..<20 {
            let frame = first.panel.frame
            first.zoomByScroll(deltaY: 3, precise: true, directionInverted: false,
                               anchorInWindow: CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY), requireSelected: false)
        }
        let zoomed = first.panel.frame
        let anchored = CGPoint(x: zoomed.minX + zoomed.width * 0.37, y: zoomed.minY + zoomed.height * 0.58)
        try require(zoomed.width > start.width && hypot(anchored.x - pointer.x, anchored.y - pointer.y) < 1.5,
                    "Repeated precise wheel events accumulated window rounding at the mouse anchor")
        first.resetSize()
    }

    private static func checkRecaptureWindowSelection(first: PinnedImageController, second: PinnedImageController) throws {
        let oldLevel = second.panel.level, oldLock = first.isLocked
        second.panel.level = .normal
        if !first.isLocked { first.toggleLock() }
        defer {
            second.panel.level = oldLevel
            if first.isLocked != oldLock { first.toggleLock() }
        }

        // Ordinary application windows remain on the desktop along with pins;
        // the capture input surface is the only window excluded from pixels.
        let ordinary = NSWindow(contentRect: first.panel.frame, styleMask: .titled, backing: .buffered, defer: false)
        ordinary.isReleasedWhenClosed = false
        ordinary.title = first.panel.title; ordinary.level = .floating
        ordinary.orderFront(nil)
        let overlay = CaptureWindow(contentRect: second.panel.frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false; overlay.level = .screenSaver
        overlay.orderFront(nil)
        let hidden = PinnedImageController(image: first.image, frame: first.panel.frame)
        hidden.show(); hidden.panel.orderOut(nil)
        let closed = PinnedImageController(image: second.image, frame: second.panel.frame)
        closed.show(); closed.closeWithoutConfirmation()
        defer { ordinary.close(); overlay.close(); hidden.closeWithoutConfirmation() }
        try require(ordinary.isVisible && overlay.isVisible && !hidden.panel.isVisible && !closed.panel.isVisible,
                    "Recapture visibility fixtures were not prepared")

        let candidates: [NSWindow] = [first.panel, second.panel, ordinary, overlay, hidden.panel, closed.panel]
        let frames = candidates.map(\.frame)
        let levels = candidates.map(\.level)
        let visibility = candidates.map(\.isVisible)
        let mousePolicy = candidates.map(\.ignoresMouseEvents)
        let locks = [first.isLocked, second.isLocked]
        let shadows = [first.panel.hasShadow, second.panel.hasShadow]
        let expected: Set<CGWindowID> = [CGWindowID(overlay.windowNumber)]
        let excluded = ScreenCaptureService.excludedCaptureWindowIDs(in: candidates)
        try require(excluded == expected, "Capture exclusion removed an ordinary window/pin or retained its input surface")
        try require(candidates.map(\.frame) == frames && candidates.map(\.level) == levels &&
                    candidates.map(\.isVisible) == visibility && candidates.map(\.ignoresMouseEvents) == mousePolicy &&
                    [first.isLocked, second.isLocked] == locks && [first.panel.hasShadow, second.panel.hasShadow] == shadows,
                    "Recapture window selection changed pin geometry, level, visibility, input, lock or shadow state")
    }

    private static func readImage(from pasteboard: NSPasteboard, matching original: CGImage) throws -> CGImage {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                try require(image.width == original.width && image.height == original.height, "Clipboard export changed original dimensions")
                return image
            }
        }
        throw failure("No decodable original image on the isolated pasteboard")
    }

    private static func fixture(seed: Int) throws -> CGImage {
        let width = 79, height = 53
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let offset = (y * width + x) * 4
            bytes[offset] = UInt8((x * 3 + seed) % 256)
            bytes[offset + 1] = UInt8((y * 5 + seed) % 256)
            bytes[offset + 2] = UInt8((x + y * 2 + seed) % 256)
        } }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw failure("Cannot create pin pixel fixture")
        }
        return image
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw failure("Cannot normalize pin pixels") }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: data, count: image.width * image.height * 4)
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.pin", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
