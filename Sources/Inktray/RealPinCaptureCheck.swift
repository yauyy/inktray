import AppKit
import ScreenCaptureKit

/// An opt-in integration check of the real ScreenCaptureKit output. Only crops
/// covered by generated fixtures are written; the desktop image stays in memory.
@MainActor enum RealPinCaptureCheck {
    static func run(directory: URL) async throws -> [String: Any] {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("No display is available") }
        let previousKey = NSApp.keyWindow
        let tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        tray.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "InkTray capture check")
        let store = PinnedImageStore()
        let ordinary = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        ordinary.isReleasedWhenClosed = false
        ordinary.hasShadow = false
        ordinary.level = .floating
        ordinary.title = "InkTray real capture check · ordinary window"
        defer {
            ordinary.close()
            store.closeAll()
            NSStatusBar.system.removeStatusItem(tray)
            if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) }
        }

        let available = screen.visibleFrame.insetBy(dx: 32, dy: 32)
        let gap: CGFloat = 20
        let width = min(120, floor((available.width - gap * 3) / 4))
        let height: CGFloat = 90
        guard width >= 80, available.height >= height else { throw failure("Display is too small for isolated capture fixtures") }
        let rowWidth = width * 4 + gap * 3
        let colors: [(String, [UInt8])] = [
            ("red", [230, 36, 48]), ("blue", [40, 85, 230]),
            ("green", [35, 200, 85]), ("control-cyan", [32, 210, 210])
        ]
        var pins: [PinnedImageController] = []
        for (index, color) in colors.enumerated() {
            let frame = CGRect(x: available.midX - rowWidth / 2 + CGFloat(index) * (width + gap),
                               y: available.midY - height / 2, width: width, height: height)
            let pin = store.pin(try solidImage(rgb: color.1), at: frame)
            pin.panel.contentView?.displayIfNeeded()
            pins.append(pin)
        }
        guard let control = pins.last else { throw failure("Control fixture was not created") }
        ordinary.setFrame(control.panel.frame.insetBy(dx: 10, dy: 10), display: false)
        ordinary.backgroundColor = NSColor(srgbRed: 235.0 / 255, green: 30.0 / 255, blue: 220.0 / 255, alpha: 1)
        ordinary.isOpaque = true
        ordinary.orderFront(nil)
        ordinary.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(180))

        let originalFrames = pins.map { $0.panel.frame }
        let originalLevels = pins.map { $0.panel.level }
        let fixtureIDs = Set(pins.compactMap { ScreenCaptureService.captureWindowID(for: $0.panel.windowNumber) })
        let appIDs = Set(NSApp.windows.compactMap { ScreenCaptureService.captureWindowID(for: $0.windowNumber) })
        let nonServerWindowNumbers = NSApp.windows.map(\.windowNumber).filter { ScreenCaptureService.captureWindowID(for: $0) == nil }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownSCIDs = Set(content.windows.filter {
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        }.map(\.windowID))

        // Ordinary InkTray windows stay in the composition: the magenta window
        // covers the cyan fixture until it is explicitly hidden below.
        let first = try await ScreenCaptureService.capture(screen)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var visibleWindowColors = colors
        visibleWindowColors[visibleWindowColors.count - 1] = ("ordinary-magenta", [235, 30, 220])
        let firstSamples = try check(first, screen: screen, pins: pins, colors: visibleWindowColors, directory: directory, prefix: "first")

        // This invokes the real coordinator cleanup, but does not simulate keys
        // or claim to verify physical Esc/menu focus behavior.
        let coordinator = CaptureCoordinator()
        var canceled = false
        coordinator.onCancel = { canceled = true }
        try coordinator.prepare(prefetch: true)
        coordinator.cancel()
        try await coordinator.start()
        try require(!NSApp.windows.contains { $0 is CaptureWindow && $0.isVisible },
                    "Delayed startup reopened a canceled capture")
        try require(canceled && pins.allSatisfy { $0.panel.isVisible }, "Canceling the capture coordinator hid or closed a fixture pin")
        try require(pins.map { $0.panel.frame } == originalFrames && pins.map { $0.panel.level } == originalLevels,
                    "Capture coordinator changed pin geometry or level")

        ordinary.orderOut(nil)
        try await Task.sleep(for: .milliseconds(150))
        let repeated = try await ScreenCaptureService.capture(screen)
        let repeatSamples = try check(repeated, screen: screen, pins: pins, colors: colors, directory: directory, prefix: "repeated")
        try require(store.items.count == 4 && pins.allSatisfy { $0.panel.isVisible }, "Repeated capture changed the retained fixture pins")
        try await checkHoverDuringStartup(on: screen, over: pins[2].panel.frame, baseline: repeated)

        // Change a known fixture behind a still-open capture overlay. The refresh
        // must see the new desktop composition, not its own frozen screenshot.
        let refresh = CaptureCoordinator(initialDisplayID:ScreenCaptureService.screenID(screen))
        refresh.preloadToolbar()
        try refresh.prepare(prefetch: true)
        try await refresh.start()
        defer { refresh.cancel() }
        guard let selection = refresh.currentSelectionView else { throw failure("Refresh selection was not installed") }
        try require(selection.isImageReady,"Real startup left the transparent input surface pending")
        let fixture = pins[2].panel.frame
        let interior = CGRect(x: fixture.minX - screen.frame.minX, y: screen.frame.maxY - fixture.maxY,
                              width: fixture.width, height: fixture.height).insetBy(dx: 4, dy: 4)
        let originalPixels = try hoverPixels(in: repeated, at: interior, on: screen)
        try require(try hoverPixels(in: selection.image, at: interior, on: screen) == originalPixels,
                    "Production startup altered the underlying fixture pixels")
        let startupSamples = try check(selection.image,screen:screen,pins:pins,colors:colors,directory:directory,prefix:"startup")
        selection.presentation.cornerRadius = 16
        selection.document.append(ImageMark(tool:.rectangle,points:[CGPoint(x:2,y:2),CGPoint(x:20,y:20)],color:.white,width:2))
        let markID = selection.document.marks[0].id
        let changedColor: [UInt8] = [245,145,35]
        let changedPin = store.pin(try solidImage(rgb:changedColor),at:control.panel.frame)
        changedPin.panel.contentView?.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(180))
        refresh.refreshSelection()
        for _ in 0..<200 {
            if !selection.presentation.isRefreshing { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try require(!selection.presentation.isRefreshing && selection.feedback == "已刷新截图","Real refresh failed: \(selection.feedback)")
        var refreshedPins = pins; refreshedPins[refreshedPins.count-1] = changedPin
        var refreshedColors = colors; refreshedColors[refreshedColors.count-1] = ("changed-orange",changedColor)
        let refreshedSamples = try check(selection.image,screen:screen,pins:refreshedPins,colors:refreshedColors,directory:directory,prefix:"refreshed")
        try require(selection.document.marks.map(\.id) == [markID] && selection.presentation.cornerRadius == 16,"Real refresh cleared annotations or radius")
        refresh.cancel(); changedPin.closeWithoutConfirmation()

        return [
            "realScreenCapture": "passed",
            "threeIndependentPinColorsAcrossRepeatedCaptures": "passed",
            "ordinaryWindowRetainedOverKnownFixtureBackground": "passed",
            "coordinatorCancelPreservesFixturePins": "passed: controlled cancel(), not physical Esc",
            "fixturePinCount": pins.count,
            "realStatusItemPresent": true,
            "nonWindowServerNumbersSafelySkipped": nonServerWindowNumbers,
            "fixtureWindowIDs": fixtureIDs.sorted().map { Int($0) },
            "fixtureIDsMissingFromNSAppWindows": fixtureIDs.subtracting(appIDs).sorted().map { Int($0) },
            "fixtureIDsMissingFromShareableContent": fixtureIDs.subtracting(ownSCIDs).sorted().map { Int($0) },
            "firstCaptureSamples": firstSamples,
            "repeatedCaptureSamples": repeatSamples,
            "startupHoverChrome": "passed: identical pending pixels before and after hover with the unfiltered input panel; border visible once ready",
            "realStartupExcludesImmediateInputOverlay":"passed: exact pixel match to the fixture without panels",
            "startupCaptureSamples":startupSamples,
            "refreshBehindOpenOverlay":"passed: changed fixture pixels captured; controls excluded; marks and radius retained",
            "refreshedCaptureSamples":refreshedSamples,
            "displayID": Int(ScreenCaptureService.screenID(screen)),
            "savedImages": "Only exact fixture-window crops; no full desktop image was saved",
            "physicalCaptureCompleteAndEscape": "not executed by this integration check"
        ]
    }

    private static func checkHoverDuringStartup(on screen: NSScreen, over fixture: CGRect, baseline: CGImage) async throws {
        let displayID = ScreenCaptureService.screenID(screen)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw failure("Missing display for startup hover check")
        }
        // Intentionally include the 1/255 input surface here. Isolate hover
        // chrome by comparing two frames with the same surface. The production
        // filter is checked separately against a panel-free baseline above.
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        ScreenCaptureService.preserveWindowFraming(config)
        config.width = baseline.width
        config.height = baseline.height
        config.showsCursor = false
        config.captureDynamicRange = .SDR
        config.colorSpaceName = CGColorSpace.sRGB

        let fixtureInView = CGRect(x: fixture.minX - screen.frame.minX, y: screen.frame.maxY - fixture.maxY,
                                   width: fixture.width, height: fixture.height)
        let highlight = CGRect(x: fixtureInView.minX + 12, y: fixtureInView.minY + 38,
                               width: fixtureInView.width - 24, height: fixtureInView.height - 48)
        guard let primaryScreen = NSScreen.screens.first else { throw failure("Missing primary display") }
        let windowBounds = highlight.offsetBy(dx: screen.frame.minX, dy: primaryScreen.frame.maxY - screen.frame.maxY)
        func moveOverWindow(in view: SelectionView, hover: Bool = true) throws {
            let mousePoint = hover ? CGPoint(x: highlight.midX, y: highlight.midY) : CGPoint(x: highlight.minX - 5, y: highlight.midY)
            guard let window = view.window,
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(mousePoint, to: nil),
                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, eventNumber: 1, clickCount: 0, pressure: 0) else {
                throw failure("Cannot deliver startup hover event")
            }
            view.mouseMoved(with: event)
            try require(view.highlightedWindow?.rect == (hover ? highlight : nil), "Unexpected startup hover target")
            view.displayIfNeeded()
        }

        var settings = UserSettings()
        settings.captureMagnifier = false
        let fixtureInterior = fixtureInView.insetBy(dx: 4, dy: 4)
        var pendingWithoutHover: Data?
        weak var input: SelectionView?
        let coordinator = CaptureCoordinator(settings: settings, capturer: { source, cursor in
            guard ScreenCaptureService.screenID(source) == displayID else {
                return try await ScreenCaptureService.capture(source, showsCursor: cursor)
            }
            guard let input, !input.isImageReady else { throw failure("Expected a pending hover surface") }
            try moveOverWindow(in: input, hover: false)
            try await Task.sleep(for: .milliseconds(100))
            let before = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            pendingWithoutHover = try hoverPixels(in: before, at: fixtureInterior, on: screen)
            try moveOverWindow(in: input)
            try await Task.sleep(for: .milliseconds(100))
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }, windowSource: { [CaptureWindowInfo(bounds: windowBounds, owner: "")] })
        defer { coordinator.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        try coordinator.prepare()
        guard let view = NSApp.windows.lazy.filter({ !existing.contains(ObjectIdentifier($0)) })
            .compactMap({ $0.contentView as? SelectionView }).first(where: { $0.screen == screen }) else {
            throw failure("Missing startup hover input surface")
        }
        input = view
        for _ in 0..<100 where view.detectedWindows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await coordinator.start()
        try require(view.isImageReady, "Startup hover did not receive its frozen desktop")

        let raw = try hoverPixels(in: baseline, at: fixtureInterior, on: screen)
        let hovered = try hoverPixels(in: view.image, at: fixtureInterior, on: screen)
        guard let pendingWithoutHover else { throw failure("Missing pending input sample") }
        try require(hovered == pendingWithoutHover, "Pending hover changed frozen fixture pixels")
        // Both the panel background and its view draw the minimum nonzero alpha.
        try require(zip(raw, hovered).allSatisfy { abs(Int($0) - Int($1)) <= 2 },
                    "Unfiltered pending surface changed pixels beyond its two 1/255 fills")

        try moveOverWindow(in: view)
        // Render synchronously so physical mouse movement cannot change the
        // injected hover while ScreenCaptureKit awaits another frame.
        let edgeArea = CGRect(x: highlight.minX - 5, y: highlight.midY - 4, width: 10, height: 8)
        guard let rendered = view.bitmapImageRepForCachingDisplay(in: edgeArea) else {
            throw failure("Cannot inspect the ready hover surface")
        }
        view.cacheDisplay(in: edgeArea, to: rendered)
        let scale = CGFloat(rendered.pixelsWide) / edgeArea.width
        let y = rendered.pixelsHigh / 2
        guard let accent = rendered.colorAt(x: Int(6 * scale), y: y),
              let center = rendered.colorAt(x: Int(9 * scale), y: y),
              let dimmed = rendered.colorAt(x: Int(1 * scale), y: y),
              let accentRGB = accent.usingColorSpace(.sRGB), let centerRGB = center.usingColorSpace(.sRGB),
              let dimmedRGB = dimmed.usingColorSpace(.sRGB) else { throw failure("Missing ready hover colors") }
        try require(centerRGB.greenComponent > dimmedRGB.greenComponent + 0.1 &&
                    abs(accentRGB.blueComponent - centerRGB.blueComponent) > 0.1,
                    "The ready hover did not draw a stroke and an undimmed window")
    }

    private static func hoverPixels(in image: CGImage, at rect: CGRect, on screen: NSScreen) throws -> Data {
        let scale = screen.backingScaleFactor
        let pixels = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let crop = image.cropping(to: pixels),
              let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: rgbaInfo),
              let storage = context.data else { throw failure("Cannot inspect startup hover fixture pixels") }
        context.setBlendMode(.copy)
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return Data(bytes: storage, count: context.bytesPerRow * crop.height)
    }

    private static func check(_ image: CGImage, screen: NSScreen, pins: [PinnedImageController],
                              colors: [(String, [UInt8])], directory: URL, prefix: String) throws -> [[String: Any]] {
        let sx = CGFloat(image.width) / screen.frame.width
        let sy = CGFloat(image.height) / screen.frame.height
        var results: [[String: Any]] = []
        for (pin, color) in zip(pins, colors) {
            let frame = pin.panel.frame
            let pixels = CGRect(x: (frame.minX - screen.frame.minX) * sx,
                                y: (screen.frame.maxY - frame.maxY) * sy,
                                width: frame.width * sx, height: frame.height * sy).integral
            guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(pixels),
                  let crop = image.cropping(to: pixels) else { throw failure("Fixture \(color.0) is outside the captured display") }
            guard let context = CGContext(data: nil, width: crop.width, height: crop.height,
                                          bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: rgbaInfo),
                  let storage = context.data else { throw failure("Cannot inspect captured fixture pixels") }
            context.setBlendMode(.copy)
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            let bytes = storage.assumingMemoryBound(to: UInt8.self)
            var sampled: [[Int]] = []
            // Nine interior points per fixture verify more than a single pixel.
            // They avoid the focus border and still span each captured window.
            for y in [0.2, 0.5, 0.8] { for x in [0.2, 0.5, 0.8] {
                let index = (Int(Double(crop.height) * y) * crop.width + Int(Double(crop.width) * x)) * 4
                let rgb = (0..<3).map { Int(bytes[index + $0]) }
                try require(zip(rgb, color.1).allSatisfy { abs($0.0 - Int($0.1)) <= 18 },
                            "Real capture lost \(color.0) pin: expected \(color.1), observed \(rgb)")
                sampled.append(rgb)
            } }
            guard let png = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]) else { throw failure("Cannot encode fixture crop") }
            let filename = "\(prefix)-\(color.0).png"
            try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
            results.append(["fixture": color.0, "sampledRGB": sampled, "crop": filename,
                            "pixelWidth": crop.width, "pixelHeight": crop.height])
        }
        return results
    }

    private static let rgbaInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    private static func solidImage(rgb: [UInt8]) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: rgbaInfo),
              let color = CGColor(colorSpace: space, components: rgb.map { CGFloat($0) / 255 } + [1]) else { throw failure("Cannot create colored pin fixture") }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        guard let image = context.makeImage() else { throw failure("Cannot create fixture image") }
        return image
    }
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Inktray.RealPinCaptureCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
