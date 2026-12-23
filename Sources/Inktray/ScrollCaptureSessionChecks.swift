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
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let session = makeSession(region: region, feed: feed, environment: environment, pasteboard: clipboard)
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

        let document = session.annotationDocument
        document.tool = .pen
        try await wait("open the stitched annotation canvas") { session.annotationSurface != nil && !session.isBusy }
        guard let surface = session.annotationSurface else { throw failure("Missing annotation surface") }
        try require(session.phase == .paused && session.isAnnotating && !session.autoScrolling &&
                    abs(surface.visiblePixels.minY - 180) < 1, "Annotating did not pause at the latest matched viewport \(surface.visiblePixels)")
        let before = feed.calls
        session.captureNext()
        try require(!session.isBusy && feed.calls == before, "An annotation triggered a new capture")
        let canvas = surface.canvas
        try drag(canvas, from: CGPoint(x: 20, y: 210), to: CGPoint(x: 135, y: 242))
        try require(document.marks.count == 1 && document.marks[0].points.first == CGPoint(x: 20, y: 210),
                    "Drawing in a scrolled viewport lost its document offset")
        document.tool = .select
        try drag(canvas, from: CGPoint(x: 60, y: 185), to: CGPoint(x: 60, y: 370))
        try await wait("overview follows the independent scroll view") { session.displayedViewport.minY == 0 }
        var sampled: NSColor?
        session.onPickColor = { sampled = $0; return true }
        session.toggleColorPicker()
        try drag(canvas, from: CGPoint(x: 30, y: 40), to: CGPoint(x: 30, y: 40))
        try require(sampled != nil && !session.isPickingColor && document.marks.count == 1,
                    "The color picker failed to sample the stitched pixels without drawing")
        for tool: MarkTool in [.rectangle, .ellipse, .arrow, .number, .mosaic] {
            document.tool = tool
            // Start the ellipse away from the previous shape's resize handles.
            let start = tool == .ellipse ? CGPoint(x: 115, y: 110) : CGPoint(x: 14, y: 14)
            try drag(canvas, from: start, to: CGPoint(x: 90, y: 70))
            try require(document.marks.last?.tool == tool, "Failed to draw \(tool.title)")
        }
        document.tool = .text
        try drag(canvas, from: CGPoint(x: 20, y: 115), to: CGPoint(x: 20, y: 115))
        guard let input = surface.panel.firstResponder as? NSTextView else { throw failure("Missing inline text input") }
        input.insertText("长图", replacementRange: NSRange(location: NSNotFound, length: 0))
        session.pauseOrResume()
        try require(!session.isAnnotating && session.phase == .capturing && document.marks.last?.text == "长图",
                    "Continue must commit pending text, keep the marks and release the scroll view")
        document.undo()
        try require(document.marks.last?.tool == .mosaic, "Undo did not remove only the last annotation")
        feed.image = crop(page, at: 270)
        session.captureNext()
        try await wait("resume after annotation") { !session.isBusy && session.snapshot?.position == 270 }
        document.redo()
        try require(document.marks.count == 7 && session.snapshot?.height == 470, "Redo changed stitched dimensions")
        var completed: CGImage?
        session.onFinish = { completed = $0 }
        session.requestFinish(action: .copy)
        clipboard.clearContents()
        clipboard.setString("newer", forType: .string)
        try await wait("newer clipboard content takes priority") { session.phase == .paused && !session.isBusy }
        try require(completed == nil && clipboard.string(forType: .string) == "newer" && session.error != nil,
                    "A delayed copy replaced the clipboard or discarded the capture")
        session.requestFinish(action: .copy)
        try await wait("finish annotated result") { session.phase == .finished && completed != nil }
        let source = page.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 470))!
        let expected = ImageRenderer.render(image: source, marks: document.marks)!
        try ScrollCaptureChecks.identical(completed!, expected, "Session completion lost annotations or changed stitched pixels")
        guard let data = clipboard.data(forType: .png), let copied = NSBitmapImageRep(data: data)?.cgImage else {
            throw failure("Missing long capture PNG on the isolated pasteboard")
        }
        try ScrollCaptureChecks.identical(copied, expected, "Long capture copy changed annotated pixels")
        for axis in ScrollCaptureAxis.allCases {
            try await checkPrepending(region: region, axis: axis)
        }

        let axisFeed = ViewportFeed(image: crop(page, at: 0))
        let axisSession = makeSession(region: region, feed: axisFeed, environment: WheelEnvironment(region: region), pasteboard: clipboard)
        defer { axisSession.cancel() }
        axisSession.setAutomatic(false); axisSession.start()
        try await wait("single-segment direction fixture") { axisSession.phase == .capturing }
        axisSession.setAxis(.horizontal)
        try await wait("axis switch restart") { axisSession.phase == .capturing && axisSession.axis == .horizontal && axisFeed.calls >= 2 }
        try require(axisSession.snapshot?.width == 160 && axisSession.snapshot?.height == 200 && axisSession.error == nil,
                    "Switching axis on one segment did not restart from the current viewport")
        let beforeCancel = clipboard.changeCount
        var cancelledCopyFinished = false
        axisSession.onFinish = { _ in cancelledCopyFinished = true }
        axisSession.requestFinish(action: .copy)
        axisSession.cancel()

        let delayed = DelayedViewport(image: crop(page, at: 0))
        let lateSession = ScrollCaptureSession(region: region, initialImage: delayed.image,
            autoScrollEnvironment: WheelEnvironment(region: region).value) { try await delayed.capture() }
        var lateFinishes = 0, cancellations = 0
        lateSession.onFinish = { _ in lateFinishes += 1 }; lateSession.onCancel = { cancellations += 1 }
        lateSession.start()
        try await wait("delayed capture continuation") { delayed.pending != nil }
        lateSession.toggleAutoScroll()
        try require(!lateSession.autoScrolling && lateSession.presentedOverlay == nil,
                    "Disabled auto-scroll accepted input during startup")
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

        // Each automatic movement is half a repeated row. Without the posted
        // command the forward and backward candidates are equally credible.
        let periodicWheel = WheelEnvironment(region: region)
        let distance = Int(floor(region.rect.height * 0.18) * scale)
        let repeated = try ScrollCaptureChecks.periodicFixture(width: 160, height: 520, period: 2 * distance, seed: 7891)
        let periodic = ScrollCaptureSession(region: region, initialImage: crop(repeated, at: 0),
            autoScrollEnvironment: periodicWheel.value) {
            crop(repeated, at: min(3, periodicWheel.commands.count) * distance)
        }
        defer { periodic.cancel() }
        periodic.start()
        try await wait("repeated list start") { periodic.phase == .capturing }
        periodic.toggleAutoScroll()
        try await wait("automatic repeated rows", timeout: 8) {
            periodic.snapshot?.position == 3 * distance || !periodic.autoScrolling
        }
        try require(periodic.snapshot?.height == 200 + 3 * distance && periodic.mismatchWarning == nil &&
                    !periodic.waitingForAlignment && periodic.autoScrolling, "Repeated rows blocked automatic scrolling")
        periodic.cancel()

        // Hold an unchanged sample until after a half-row drag. Recording the
        // new frame origin against the old pixels would lose the only tie break.
        let inFlight = DelayedViewport(image: crop(repeated, at: 0))
        var sampleCount = 0
        let dragging = ScrollCaptureSession(region: region, document: ImageDocument(image: inFlight.image),
            autoScrollEnvironment: WheelEnvironment(region: region).value) { captured in
            sampleCount += 1
            if sampleCount == 2 { return try await inFlight.capture() }
            let offset = Int(((region.rect.minY - captured.rect.minY) * scale).rounded())
            return crop(repeated, at: offset)
        }
        defer { dragging.cancel(); inFlight.resolve() }
        dragging.start()
        try await wait("automatic sample in flight") { inFlight.pending != nil }
        dragging.dragSelectionFrame(.zero, beginning: true)
        dragging.dragSelectionFrame(CGPoint(x: 0, y: -CGFloat(distance) / scale), beginning: false)
        dragging.endDragSelectionFrame()
        inFlight.resolve()
        try await wait("pending drag after late sample") { !dragging.isBusy && sampleCount >= 3 }
        try require(dragging.snapshot?.position == distance && dragging.currentFrameMatched &&
                    dragging.snapshot?.height == 200 + distance && dragging.mismatchWarning == nil,
                    "An in-flight sample consumed the drag displacement or blocked its final frame")
        dragging.cancel()

        let layoutFeed = ViewportFeed(image: crop(page, at: 0))
        var measurements: [[String: Any]] = []
        for skin in CaptureSkin.toolbarChoices {
            let layout = makeSession(region: region, feed: layoutFeed, environment: WheelEnvironment(region: region))
            defer { layout.cancel() }
            layout.updateToolbarSkin(skin)
            try render(layout, state: "ready", directory: directory, measurements: &measurements)
            layout.setAutomatic(false); layout.start()
            try await wait("toolbar collecting layout") { layout.phase == .capturing }
            try render(layout, state: "capturing", directory: directory, measurements: &measurements)
            layout.pauseOrResume()
            try require(layout.phase == .paused, "Pause did not expose the resume action")
            try render(layout, state: "paused", directory: directory, measurements: &measurements)
            let compact = NSHostingView(rootView: ScrollCaptureToolbar(session: layout, availableWidth: 800))
            compact.layoutSubtreeIfNeeded()
            let compactSize = compact.fittingSize
            try require((400...784).contains(compactSize.width) && (90...104).contains(compactSize.height),
                        "Narrow screen must keep both tool rows visible: \(skin) \(compactSize)")
        }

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
        let dragSession = ScrollCaptureSession(region: region, document: ImageDocument(image: crop(page, at: 0)),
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
        dragSession.toggleColorPicker()
        try await wait("color picker after drag") { dragSession.annotationSurface != nil && !dragSession.isBusy }
        try require(!dragSession.dragExtendCompleted && dragSession.isPickingColor &&
                    dragSession.annotationSurface?.canvas.pickColor != nil,
                    "Drag feedback obscured the color picker or prevented opening its canvas")
        dragSession.cancel()

        // Horizontal drag must lock Y axis.
        let horizontalPage = try fixture(width: 520, height: 200, seed: 7381)
        let hRegion = CaptureMediaRegion(displayID: region.displayID, screenFrame: region.screenFrame,
                                         rect: CGRect(x: screen.frame.midX - 80 / scale, y: screen.frame.midY - 100 / scale,
                                                      width: 160 / scale, height: 200 / scale), scale: scale)
        let initial = horizontalPage.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 200))!
        let hSession = ScrollCaptureSession(region: hRegion, document: ImageDocument(image: initial),
                                            defaultAxis: .horizontal,
                                            autoScrollEnvironment: WheelEnvironment(region: hRegion).value) { _ in
            initial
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
        try require(axisSession.phase == .cancelled && !cancelledCopyFinished && clipboard.changeCount == beforeCancel,
                    "A cancelled copy finished or changed the pasteboard")

        return ["automaticStableSampling": "passed", "manualCaptureAppend": "passed",
                "inlineAnnotations": "passed: all drawing tools, text commit, resume, undo and redo, precise export",
                "copyOnIsolatedPasteboard": "passed: newer content preserved, retry, annotated PNG and cancel",
                "prependPreservesAnnotations": "passed: both axes", "pauseAndResume": "passed",
                "singleSegmentAxisRestart": "passed", "lateCaptureAfterCancelIgnored": "passed",
                "missingPermissionIsReadOnly": "passed", "pointerOutsideWaits": "passed", "stableFrameEmitsInjectedWheel": "passed",
                "pauseAndCancelStopWheel": "passed", "threeUnchangedAttemptsStopWheel": "passed",
                "automaticHalfRowMovement": "passed: matched three repeated rows using actual posted steps",
                "recoverableMismatchAutoResumes": "passed", "axisLockedSelectionFrameDrag": "passed",
                "dragDuringAutomaticSample": "passed", "colorPickerClearsDragFeedback": "passed",
                "previewConstantWidthAndNonDestructiveReverseScroll": "passed",
                "toolbarActionsRestUnselectedWithVisibleAxisSelection": "passed",
                "toolbarLayouts": measurements, "previewAndStatusLayouts": previewLayouts,
                "source": "generated pixels and fake wheel environment; real display geometry only; no desktop capture, visible UI, real wheel events or permission changes"]
    }

    /// Exercise AppKit's normal mouse handlers, including flipped scroll coordinates.
    static func drag(_ canvas: CanvasView, from start: CGPoint, to end: CGPoint) throws {
        func event(_ type: NSEvent.EventType, _ pixel: CGPoint) throws -> NSEvent {
            let point = CGPoint(x: pixel.x * canvas.bounds.width / canvas.document.size.width,
                                y: pixel.y * canvas.bounds.height / canvas.document.size.height)
            guard let window = canvas.window,
                  let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw failure("Cannot create local canvas events")
            }
            return event
        }
        canvas.mouseDown(with: try event(.leftMouseDown, start))
        canvas.mouseDragged(with: try event(.leftMouseDragged, end))
        canvas.mouseUp(with: try event(.leftMouseUp, end))
    }

    private static func checkPrepending(region: CaptureMediaRegion, axis: ScrollCaptureAxis) async throws {
        let page = try fixture(width: 400, height: 400)
        let offset = axis == .vertical ? CGPoint(x: 0, y: 80) : CGPoint(x: 80, y: 0)
        let rect = CGRect(x: 0, y: 0, width: 160, height: 200)
        let feed = ViewportFeed(image: page.cropping(to: rect.offsetBy(dx: offset.x, dy: offset.y))!)
        let session = ScrollCaptureSession(region: region, document: ImageDocument(image: feed.image), defaultAxis: axis,
            autoScrollEnvironment: WheelEnvironment(region: region).value) { _ in feed.image }
        defer { session.cancel() }
        session.setAutomatic(false)
        session.start()
        try await wait("prepare reverse scroll") { session.phase == .capturing }
        let doc = session.annotationDocument
        doc.tool = .arrow
        try await wait("annotate first viewport") { session.annotationSurface != nil }
        let start = CGPoint(x: 30, y: 38)
        try drag(session.annotationSurface!.canvas, from: start, to: CGPoint(x: 95, y: 92))
        let original = doc.marks[0]
        doc.undo()
        session.pauseOrResume()
        feed.image = page.cropping(to: rect)!
        session.captureNext()
        try await wait("prepend") { !session.isBusy }
        try require(session.snapshot?.lowerBound == -80, "Did not prepend \(axis) content")
        doc.redo()
        doc.tool = .rectangle
        try await wait("reopen after prepending") { session.annotationSurface != nil }
        let shifted = original.translated(by: offset)
        try require(doc.marks.first?.points == shifted.points && doc.marks.first?.id == original.id,
                    "Prepending \(axis) broke mark geometry or redo")
        let base = page.cropping(to: CGRect(x: 0, y: 0, width: rect.width + offset.x, height: rect.height + offset.y))!
        let expected = ImageRenderer.render(image: base, marks: [shifted])!
        var result: CGImage?
        session.onFinish = { result = $0 }
        session.requestFinish(action: .save)
        try await wait("export after prepending") { result != nil }
        try ScrollCaptureChecks.identical(result!, expected, "Reopened canvas did not match the \(axis) stitched output")
    }

    private static func makeSession(region: CaptureMediaRegion, feed: ViewportFeed, environment: WheelEnvironment,
                                    pasteboard: NSPasteboard = .general) -> ScrollCaptureSession {
        ScrollCaptureSession(region: region, document: ImageDocument(image: feed.image),
                             autoScrollEnvironment: environment.value, pasteboard: pasteboard) { _ in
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
        let skin = session.toolbarSkin
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: ScrollCaptureToolbar(session: session, availableWidth: 960))
            host.sizingOptions = [.intrinsicContentSize]; host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 52),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            defer { window.contentView = nil; window.close() }
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            try require(size.width > 400 && size.width <= 960 && abs(size.height - 48) < 0.01,
                        "\(skin) \(state) \(name) toolbar must fit a single 48 pt row: \(size)")
            window.setContentSize(size); host.frame = CGRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Cannot render compact toolbar") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode compact toolbar") }
            let prefix = skin == .system ? "scroll-toolbar" : "scroll-toolbar-\(skin.rawValue)"
            let filename = "\(prefix)-\(state)-\(name).png"
            try data.write(to: directory.appendingPathComponent(filename))
            try checkRestingControls(bitmap, size: size, skin: skin, file: filename)
            measurements.append(["skin": skin.rawValue, "state": state, "appearance": name,
                                 "width": size.width, "height": size.height, "file": filename])
        }
    }

    /// Compare the margins inside each button, clear of the glyphs. The adjacent
    /// commands provide a reference on the very same material and pixel row.
    private static func checkRestingControls(_ bitmap: NSBitmapImageRep, size: CGSize,
                                             skin: CaptureSkin, file: String) throws {
        func contrast(_ x1: CGFloat, _ x2: CGFloat, dy: CGFloat = 0) throws -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            let y = Int(CGFloat(bitmap.pixelsHigh) / 2 + dy * scale)
            guard let a = bitmap.colorAt(x: Int(x1 * scale), y: y)?.usingColorSpace(.sRGB),
                  let b = bitmap.colorAt(x: Int(x2 * scale), y: y)?.usingColorSpace(.sRGB) else {
                throw failure("Cannot sample toolbar background in \(file)")
            }
            return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                       abs(a.blueComponent - b.blueComponent), abs(a.alphaComponent - b.alphaComponent))
        }
        let trailing = size.width - AppStyle.Space.sm - (skin == .glass ? CaptureChromeLayout.glassExpansionInset : 0)
        let button = AppStyle.Size.iconButton, pitch = button + CaptureChromeLayout.buttonSpacing
        func center(_ fromRight: Int) -> CGFloat { trailing - button / 2 - CGFloat(fromRight) * pitch }
        // From right: cancel, copy, save, pin, start/pause/resume, auto-scroll.
        for (name, action, neighbor) in [("copy", 1, 2), ("playback", 4, 5)] {
            for dx: CGFloat in [-12, 12] {
                let difference = try contrast(center(action) + dx, center(neighbor) + dx)
                try require(difference < 0.02, "\(file): unexpected highlight on \(name), contrast \(difference)")
            }
            let visible = try (-8...8).contains { try contrast(center(action) + CGFloat($0), center(action) - 12) > 0.04 }
            try require(visible, "\(file): missing \(name) glyph")
        }
        let axisRight = trailing - 6 * pitch, segment: CGFloat = 90 / 2
        let axisContrast = try contrast(axisRight - 1.5 * segment, axisRight - 0.5 * segment, dy: -9)
        try require(axisContrast > 0.025, "\(file): the selected direction lost its background")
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
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.scroll-session", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
