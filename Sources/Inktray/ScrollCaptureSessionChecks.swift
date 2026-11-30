import AppKit
import SwiftUI

/// Generated images and injected wheel commands only. No screen capture, real
/// scrolling, permission request, or visible test window is used by this suite.
@MainActor enum ScrollCaptureSessionChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("Missing display geometry") }
        let scale = screen.backingScaleFactor
        let region = CaptureMediaRegion(displayID: ScreenCaptureService.screenID(screen), screenFrame: screen.frame,
            rect: CGRect(x: screen.frame.midX - 80 / scale, y: screen.frame.midY - 100 / scale,
                         width: 160 / scale, height: 200 / scale), scale: scale)
        let page = try fixture(width: 160, height: 720)
        let feed = ViewportFeed(image: crop(page, at: 0))
        let environment = WheelEnvironment(region: region)
        let session = makeSession(region: region, feed: feed, environment: environment)
        defer { session.cancel() }
        session.start()
        try await wait("initial sampling") { session.phase == .capturing && !session.isBusy && feed.calls >= 2 }
        try require(session.automatic && session.currentFrameMatched && session.snapshot?.height == 200,
                    "Starting did not automatically sample and match the initial viewport")
        session.setAutomatic(false)
        for offset in [90, 180] {
            feed.image = crop(page, at: offset)
            session.captureNext()
            try await wait("manual viewport append") { !session.isBusy && session.snapshot?.position == offset }
        }
        try require(session.snapshot?.height == 380 && session.snapshot?.segmentCount == 3,
                    "Manual capture did not append only newly scrolled content")
        session.setScrollDirection(-1)
        let callsBeforeIdle = feed.calls
        session.setAutomatic(true)
        try await wait("idle samples retain chosen direction") { !session.isBusy && feed.calls >= callsBeforeIdle + 2 }
        try require(session.scrollDirection == -1, "An unchanged frame overwrote the user's selected scroll direction")
        session.setAutomatic(false)

        // The live viewport has moved since the most recent sampling. Crop must
        // re-match it rather than using the stale position at y=180.
        feed.image = crop(page, at: 50)
        session.cropBeforeCurrent()
        try await wait("crop before live viewport") { !session.isBusy }
        try require(session.phase == .paused && session.error == nil && session.snapshot?.height == 330 &&
                    session.snapshot?.position == 50 && session.snapshot?.viewportRect.minY == 0,
                    "Crop-before used a stale viewport instead of the current live image")
        feed.image = crop(page, at: 120)
        session.cropAfterCurrent()
        try await wait("crop after live viewport") { !session.isBusy }
        try require(session.error == nil && session.snapshot?.height == 270 && session.snapshot?.position == 120 &&
                    session.snapshot?.viewportRect.minY == 70 && session.currentFrameMatched,
                    "Crop-after did not retain the correct live viewport and earlier cropped content")
        session.pauseOrResume()
        try require(session.phase == .capturing, "Paused crop did not resume")
        session.pauseOrResume()
        try require(session.phase == .paused && session.snapshot?.height == 270,
                    "Pause lost the trusted crop result")
        var completed: CGImage?
        session.onFinish = { completed = $0 }
        session.requestFinish()
        try await wait("finish cropped result") { session.phase == .finished && completed != nil }
        try identical(completed!, page.cropping(to: CGRect(x: 0, y: 50, width: 160, height: 270))!,
                      "Session completion exported stale or damaged cropped pixels")

        let axisFeed = ViewportFeed(image: crop(page, at: 0))
        let axisSession = makeSession(region: region, feed: axisFeed, environment: WheelEnvironment(region: region))
        defer { axisSession.cancel() }
        axisSession.setAutomatic(false); axisSession.start()
        try await wait("single-segment direction fixture") { axisSession.phase == .capturing }
        axisSession.setAxis(.horizontal)
        try await wait("axis switch restart") { axisSession.phase == .capturing && axisSession.axis == .horizontal && axisFeed.calls >= 2 }
        try require(axisSession.snapshot?.width == 160 && axisSession.snapshot?.height == 200 && axisSession.error == nil,
                    "Switching axis on one segment did not restart from the current viewport")
        axisSession.cancel()

        let delayed = DelayedViewport(image: crop(page, at: 0))
        let lateSession = ScrollCaptureSession(region: region, initialImage: delayed.image,
            autoScrollEnvironment: WheelEnvironment(region: region).value) { try await delayed.capture() }
        var lateFinishes = 0, cancellations = 0
        lateSession.onFinish = { _ in lateFinishes += 1 }; lateSession.onCancel = { cancellations += 1 }
        lateSession.start()
        try await wait("delayed capture continuation") { delayed.pending != nil }
        lateSession.cancel(); delayed.resolve()
        try await wait("late capture completion") { delayed.returned }
        await Task.yield()
        try require(lateSession.phase == .cancelled && lateSession.snapshot == nil && !lateSession.isBusy &&
                    lateFinishes == 0 && cancellations == 1, "A late capture revived a cancelled session")

        let deniedFeed = ViewportFeed(image: crop(page, at: 0))
        let deniedWheel = WheelEnvironment(region: region); deniedWheel.permission = false
        let denied = makeSession(region: region, feed: deniedFeed, environment: deniedWheel)
        defer { denied.cancel() }
        denied.toggleAutoScroll()
        try require(denied.autoScrollPermissionRequired && !denied.autoScrolling && denied.phase == .ready &&
                    deniedFeed.calls == 0 && deniedWheel.commands.isEmpty,
                    "Missing wheel permission started scrolling, capture or a permission request")
        denied.cancel()

        let activeFeed = ViewportFeed(image: crop(page, at: 0))
        let activeWheel = WheelEnvironment(region: region)
        activeWheel.pointer = CGPoint(x: region.rect.maxX + 10, y: region.rect.maxY + 10)
        let active = makeSession(region: region, feed: activeFeed, environment: activeWheel)
        defer { active.cancel() }
        active.start(); try await wait("auto-scroll fixture start") { active.phase == .capturing }
        active.toggleAutoScroll()
        try await Task.sleep(for: .milliseconds(560))
        try require(active.autoScrolling && activeWheel.commands.isEmpty,
                    "Automatic scrolling emitted a wheel command outside the selected range")
        activeWheel.pointer = CGPoint(x: region.rect.midX, y: region.rect.midY)
        try await wait("stable frame emits fake wheel") { !activeWheel.commands.isEmpty }
        try require(activeWheel.commands[0].verticalPixels < 0 && activeWheel.commands[0].horizontalPixels == 0,
                    "The first automatic wheel command did not follow the configured vertical direction")
        active.pauseOrResume()
        let pausedCount = activeWheel.commands.count
        try await Task.sleep(for: .milliseconds(560))
        try require(active.phase == .paused && !active.autoScrolling && activeWheel.commands.count == pausedCount,
                    "Pausing left an automatic wheel operation running")
        active.pauseOrResume(); active.toggleAutoScroll()
        try await wait("automatic scrolling resumes explicitly") { activeWheel.commands.count > pausedCount }
        active.cancel()
        let cancelledCount = activeWheel.commands.count
        try await Task.sleep(for: .milliseconds(560))
        try require(active.phase == .cancelled && !active.autoScrolling && activeWheel.commands.count == cancelledCount,
                    "Cancelling left a wheel operation or sampling task alive")

        let unchangedWheel = WheelEnvironment(region: region)
        let unchanged = makeSession(region: region, feed: ViewportFeed(image: crop(page, at: 0)), environment: unchangedWheel)
        defer { unchanged.cancel() }
        unchanged.start(); try await wait("unchanged-page fixture start") { unchanged.phase == .capturing }
        unchanged.toggleAutoScroll()
        try await wait("unchanged-page automatic stop") { !unchanged.autoScrolling && unchangedWheel.commands.count >= 3 }
        try require(unchangedWheel.commands.count == 3 && unchanged.phase == .capturing && unchanged.status.contains("未检测到新内容"),
                    "Three unchanged scroll attempts did not stop wheel movement while preserving manual capture")
        unchanged.cancel()

        let layoutFeed = ViewportFeed(image: crop(page, at: 0))
        let layout = makeSession(region: region, feed: layoutFeed, environment: WheelEnvironment(region: region))
        defer { layout.cancel() }
        var measurements: [[String: Any]] = []
        try render(layout, state: "ready", directory: directory, measurements: &measurements)
        layout.setAutomatic(false); layout.start()
        try await wait("toolbar collecting layout") { layout.phase == .capturing }
        try render(layout, state: "capturing", directory: directory, measurements: &measurements)
        layout.pauseOrResume()
        try render(layout, state: "paused", directory: directory, measurements: &measurements)
        layout.cancel()

        // Recoverable alignment mismatch must keep automatic sampling alive instead of pausing forever.
        let recoverFeed = ViewportFeed(image: crop(page, at: 0))
        let recoverSession = makeSession(region: region, feed: recoverFeed, environment: WheelEnvironment(region: region))
        defer { recoverSession.cancel() }
        recoverSession.start()
        try await wait("recover start") { recoverSession.phase == .capturing && !recoverSession.isBusy }
        recoverFeed.image = try fixture(width: 160, height: 200, seed: 999111)
        try await wait("recoverable mismatch warning") { !recoverSession.currentFrameMatched && recoverSession.mismatchWarning != nil }
        try require(recoverSession.phase == .capturing, "Recoverable alignment mismatch permanently paused the session")
        recoverFeed.image = crop(page, at: 90)
        try await wait("automatic recovery stitch") {
            recoverSession.currentFrameMatched && recoverSession.mismatchWarning == nil && recoverSession.snapshot?.height == 290
        }
        recoverSession.cancel()

        // Dragging the move button during capture locks movement to the capture axis and scans new pixels.
        let dragStartRect = region.rect
        let dragSession = ScrollCaptureSession(region: region, initialImage: crop(page, at: 0),
                                               autoScrollEnvironment: WheelEnvironment(region: region).value) { currentRegion in
            let dy = Int(((dragStartRect.minY - currentRegion.rect.minY) * scale).rounded())
            let clampedOffset = min(max(0, dy), 520)
            return crop(page, at: clampedOffset)
        }
        defer { dragSession.cancel() }
        dragSession.start()
        try await wait("drag start") { dragSession.phase == .capturing && !dragSession.isBusy }
        dragSession.dragSelectionFrame(.zero, beginning: true)
        dragSession.dragSelectionFrame(CGPoint(x: 42, y: -60), beginning: false)
        try require(abs(dragSession.region.rect.minX - dragStartRect.minX) < 0.001 &&
                    abs(dragSession.region.rect.minY - (dragStartRect.minY - 60)) < 0.001,
                    "Vertical drag did not lock X axis: \(dragSession.region.rect)")
        dragSession.endDragSelectionFrame()
        try await wait("drag extend append") { !dragSession.isBusy && (dragSession.snapshot?.height ?? 0) > 200 }
        try require(dragSession.dragExtendCompleted, "Drag scanning did not mark completion feedback")
        dragSession.cancel()

        // Horizontal drag must lock Y axis.
        let horizontalPage = try fixture(width: 520, height: 200, seed: 7381)
        let hRegion = CaptureMediaRegion(displayID: region.displayID, screenFrame: region.screenFrame,
                                         rect: CGRect(x: screen.frame.midX - 80 / scale, y: screen.frame.midY - 100 / scale,
                                                      width: 160 / scale, height: 200 / scale), scale: scale)
        let hSession = ScrollCaptureSession(region: hRegion, initialImage: horizontalPage.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 200))!,
                                            defaultAxis: .horizontal,
                                            autoScrollEnvironment: WheelEnvironment(region: hRegion).value) { _ in
            horizontalPage.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 200))!
        }
        defer { hSession.cancel() }
        hSession.setAutomatic(false); hSession.start()
        try await wait("horizontal drag start") { hSession.phase == .capturing }
        hSession.dragSelectionFrame(.zero, beginning: true)
        hSession.dragSelectionFrame(CGPoint(x: 50, y: 45), beginning: false)
        try require(abs(hSession.region.rect.minY - hRegion.rect.minY) < 0.001 &&
                    abs(hSession.region.rect.minX - (hRegion.rect.minX + 50)) < 0.001,
                    "Horizontal drag did not lock Y axis: \(hSession.region.rect)")
        hSession.endDragSelectionFrame()
        hSession.cancel()

        // Render preview card and status pill across light and dark appearances,
        // and verify preview width never shrinks as height grows or when scrolling back.
        let previewFeed = ViewportFeed(image: crop(page, at: 0))
        let previewSession = makeSession(region: region, feed: previewFeed, environment: WheelEnvironment(region: region))
        defer { previewSession.cancel() }
        previewSession.setAutomatic(false); previewSession.start()
        try await wait("preview render start") { previewSession.phase == .capturing && !previewSession.isBusy }
        let initialPreviewWidth = ScrollCapturePreview(session: previewSession, availableSize: CGSize(width: 220, height: 320)).imageSize.width
        for offset in [90, 180, 270, 360] {
            previewFeed.image = crop(page, at: offset)
            previewSession.captureNext()
            try await wait("preview stitch \(offset)") { !previewSession.isBusy && previewSession.snapshot?.position == offset }
        }
        let grownPreviewWidth = ScrollCapturePreview(session: previewSession, availableSize: CGSize(width: 220, height: 320)).imageSize.width
        try require(grownPreviewWidth == initialPreviewWidth && grownPreviewWidth > 0,
                    "Preview width shrank as stitched height increased: \(initialPreviewWidth) -> \(grownPreviewWidth)")
        // Scrolling back into covered content must only relocate the viewport, never trim or restart.
        previewFeed.image = crop(page, at: 90)
        previewSession.captureNext()
        try await wait("preview reverse relocate") { !previewSession.isBusy && previewSession.snapshot?.position == 90 }
        try require(previewSession.snapshot?.height == 560, "Scrolling backwards discarded already stitched pixels")
        previewFeed.image = crop(page, at: 360)
        previewSession.captureNext()
        try await wait("preview return to bottom") { !previewSession.isBusy && previewSession.snapshot?.position == 360 }
        let previewLayouts = try renderPreviewAndStatus(previewSession, directory: directory)
        previewSession.cancel()

        return ["automaticStableSampling": "passed", "manualCaptureAppend": "passed",
                "cropRematchesCurrentLiveViewport": "passed: both edges; exact retained output pixels", "pauseAndResume": "passed",
                "singleSegmentAxisRestart": "passed", "lateCaptureAfterCancelIgnored": "passed",
                "missingPermissionIsReadOnly": "passed", "pointerOutsideWaits": "passed", "stableFrameEmitsInjectedWheel": "passed",
                "pauseAndCancelStopWheel": "passed", "threeUnchangedAttemptsStopWheel": "passed",
                "recoverableMismatchAutoResumes": "passed", "axisLockedSelectionFrameDrag": "passed",
                "previewConstantWidthAndNonDestructiveReverseScroll": "passed",
                "toolbarLayouts": measurements, "previewAndStatusLayouts": previewLayouts,
                "source": "generated pixels and fake wheel environment; real display geometry only; no desktop capture, visible UI, real wheel events or permission changes"]
    }

    private static func makeSession(region: CaptureMediaRegion, feed: ViewportFeed, environment: WheelEnvironment) -> ScrollCaptureSession {
        ScrollCaptureSession(region: region, initialImage: feed.image, autoScrollEnvironment: environment.value) {
            feed.calls += 1; return feed.image
        }
    }

    @MainActor private final class ViewportFeed {
        var image: CGImage
        var calls = 0
        init(image: CGImage) { self.image = image }
    }
    @MainActor private final class DelayedViewport {
        let image: CGImage
        var pending: CheckedContinuation<CGImage, Error>?
        var returned = false
        init(image: CGImage) { self.image = image }
        func capture() async throws -> CGImage {
            let result = try await withCheckedThrowingContinuation { pending = $0 }
            returned = true; return result
        }
        func resolve() { let continuation = pending; pending = nil; continuation?.resume(returning: image) }
        deinit { pending?.resume(throwing: CancellationError()) }
    }
    @MainActor private final class WheelEnvironment {
        var pointer: CGPoint
        var permission = true
        var commands: [ScrollCaptureAutoScroller.WheelCommand] = []
        let target = ScrollCaptureAutoScroller.Target(windowID: 4827, processID: 993)
        init(region: CaptureMediaRegion) { pointer = CGPoint(x: region.rect.midX, y: region.rect.midY) }
        var value: ScrollCaptureAutoScroller.Environment {
            ScrollCaptureAutoScroller.Environment(pointer: { self.pointer }, permission: { self.permission },
                isOverControls: { _ in false }, targetAtPoint: { _ in self.target },
                post: { self.commands.append($0); return true }, uptime: { ProcessInfo.processInfo.systemUptime })
        }
    }

    private static func render(_ session: ScrollCaptureSession, state: String, directory: URL,
                               measurements: inout [[String: Any]]) throws {
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: ScrollCaptureToolbar(session: session))
            host.sizingOptions = [.intrinsicContentSize]; host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 52),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            try require(size.width.isFinite && size.height.isFinite && size.width > 400 && size.width <= 680 &&
                        size.height >= 30 && size.height <= 52, "Compact \(state) toolbar exceeded 680 × 52 pt: \(size)")
            window.setContentSize(size); host.frame = CGRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Cannot render compact toolbar") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode compact toolbar") }
            let filename = "scroll-toolbar-\(state)-\(name).png"
            try data.write(to: directory.appendingPathComponent(filename))
            measurements.append(["state": state, "appearance": name, "width": size.width, "height": size.height, "file": filename])
        }
    }

    private static func wait(_ name: String, timeout: TimeInterval = 5,
                             _ condition: @MainActor () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure("Timed out waiting for \(name)") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
    private static func renderPreviewAndStatus(_ session: ScrollCaptureSession, directory: URL) throws -> [[String: Any]] {
        var results: [[String: Any]] = []
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let previewView = ScrollCapturePreview(session: session, availableSize: CGSize(width: 220, height: 480))
            let total = previewView.totalSize
            try require(total.width > 80 && total.height > 200, "Preview card collapsed to invalid size: \(total)")
            let host = NSHostingView(rootView: previewView)
            host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: total), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.frame = CGRect(origin: .zero, size: total); host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Cannot render scroll preview") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode scroll preview") }
            let file = "scroll-preview-\(name).png"
            try data.write(to: directory.appendingPathComponent(file))
            results.append(["component": "preview", "appearance": name, "width": total.width, "height": total.height, "file": file])

            let statusHost = NSHostingView(rootView: ScrollCaptureStatusPill(session: session))
            statusHost.sizingOptions = [.intrinsicContentSize]; statusHost.appearance = NSAppearance(named: appearance)
            let statusWin = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
            statusWin.isReleasedWhenClosed = false; statusWin.contentView = statusHost
            defer { statusWin.contentView = nil; statusWin.close() }
            statusHost.layoutSubtreeIfNeeded()
            let sSize = statusHost.fittingSize
            try require(sSize.width > 40 && sSize.height > 20, "Status pill collapsed: \(sSize)")
            statusWin.setContentSize(sSize); statusHost.frame = CGRect(origin: .zero, size: sSize); statusHost.layoutSubtreeIfNeeded()
            guard let sBmp = statusHost.bitmapImageRepForCachingDisplay(in: statusHost.bounds),
                  let sData = { statusHost.cacheDisplay(in: statusHost.bounds, to: sBmp); return sBmp.representation(using: .png, properties: [:]) }() else {
                throw failure("Cannot render status pill")
            }
            let sFile = "scroll-status-\(name).png"
            try sData.write(to: directory.appendingPathComponent(sFile))
            results.append(["component": "status", "appearance": name, "width": sSize.width, "height": sSize.height, "file": sFile])
        }
        return results
    }

    private static func fixture(width: Int, height: Int) throws -> CGImage {
        try fixture(width: width, height: height, seed: 4827)
    }

    private static func fixture(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let output = storage.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                var value = (UInt64(x / 3) &* 0x9E3779B97F4A7C15) ^ (UInt64(y / 3) &* 0xBF58476D1CE4E5B9) ^ seed
                value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
                let index = (y * width + x) * 4
                output[index] = UInt8(truncatingIfNeeded: value); output[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
                output[index + 2] = UInt8(truncatingIfNeeded: value >> 16); output[index + 3] = 255
            } }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw failure("Cannot create session viewport fixture") }
        return image
    }
    private static func crop(_ page: CGImage, at offset: Int) -> CGImage {
        page.cropping(to: CGRect(x: 0, y: offset, width: 160, height: 200))!
    }
    private static func identical(_ actual: CGImage, _ expected: CGImage, _ message: String) throws {
        try require(actual.width == expected.width && actual.height == expected.height, message)
        func pixels(_ image: CGImage) throws -> Data {
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Cannot compare session output") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: context.data!, count: image.width * image.height * 4)
        }
        try require(try pixels(actual) == pixels(expected), message)
    }
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.scroll-session", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
