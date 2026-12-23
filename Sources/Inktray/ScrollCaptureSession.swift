import AppKit
import SwiftUI
import Combine

enum ScrollCaptureCompletionAction { case preview, pin, save, copy }

@MainActor final class ScrollCaptureSession: ObservableObject {
    enum Phase: Equatable { case ready, starting, capturing, paused, finishing, finished, cancelled }
    enum Overlay: Equatable { case axis, autoScrollPermission }

    @Published private(set) var phase = Phase.ready
    @Published private(set) var toolbarSkin: CaptureSkin
    @Published private(set) var presentedOverlay: Overlay?
    @Published private(set) var axis: ScrollCaptureAxis
    @Published private(set) var automatic = true
    @Published private(set) var isBusy = false
    @Published private(set) var snapshot: ScrollCaptureSnapshot? {
        didSet {
            // The engine's origin moves only when a strip is prepended or removed.
            let shift = (oldValue?.lowerBound ?? 0) - (snapshot?.lowerBound ?? 0)
            if shift != 0, snapshot != nil {
                let delta = axis == .vertical ? CGPoint(x: 0, y: shift) : CGPoint(x: shift, y: 0)
                annotationDocument.replaceBackground(annotationDocument.image, shiftingMarksBy: delta)
            }
            if oldValue?.thumbnail !== snapshot?.thumbnail || shift != 0 { updateAnnotatedPreview() }
        }
    }
    let annotationDocument: ImageDocument
    @Published private(set) var isAnnotating = false
    @Published private(set) var isPickingColor = false
    @Published private(set) var annotationViewport: CGRect?
    @Published private var annotatedPreview: CGImage?
    private(set) var annotationSurface: ScrollCaptureAnnotationSurface?
    private var annotationObservers = Set<AnyCancellable>()
    var onPickColor: ((NSColor) -> Bool)?
    var displayedViewport: CGRect { annotationViewport ?? snapshot?.viewportRect ?? .zero }
    @Published private(set) var currentFrameMatched = false
    @Published private(set) var scrollDirection = 1
    @Published private(set) var autoScrolling = false
    @Published private(set) var autoScrollWaitingForPointer = false
    @Published private(set) var showPreview = true
    @Published private(set) var autoScrollPermissionRequired = false
    @Published private(set) var isDraggingSelectionFrame = false
    @Published private(set) var dragExtendCompleted = false
    @Published private(set) var hitScrollBoundary = false
    @Published private(set) var mismatchWarning: String?
    @Published private(set) var error: String?
    @Published private(set) var status = "选好方向后开始，再回到原窗口滚动。"
    @Published private(set) var region: CaptureMediaRegion

    var onFinish: ((CGImage) -> Void)?
    var onCancel: (() -> Void)?
    private(set) var completionAction = ScrollCaptureCompletionAction.preview

    private let initialImage: CGImage
    private let pasteboard: NSPasteboard
    private let captureRegion: @MainActor (CaptureMediaRegion) async throws -> CGImage
    private let autoScrollEnvironment: ScrollCaptureAutoScroller.Environment?
    private weak var targetApplication: NSRunningApplication?
    private var engine: ScrollCaptureEngine?
    private var automaticTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?
    private var extendBannerTask: Task<Void, Never>?
    private var generation = 0
    private var fingerprint: ScrollCaptureFingerprint?
    private var unresolvedFrame: ScrollCaptureFingerprint?
    private var matchedOrigin: CGPoint?
    private var wheelPixels: CGFloat = 0
    var waitingForAlignment: Bool { unresolvedFrame != nil }
    private var lastSampleWasMoving = false
    private var unchangedSamples = 0, alignmentFailures = 0
    private var panel: MediaCapturePanel?
    private var border: MediaCapturePanel?
    private var borderView: ScrollCaptureBorderView?
    private var hosting: NSHostingView<ScrollCaptureToolbar>?
    private var previewPanel: MediaCapturePanel?
    private var previewHosting: NSHostingView<ScrollCapturePreview>?
    private var statusPanel: MediaCapturePanel?
    private var statusHosting: NSHostingView<ScrollCaptureStatusPill>?
    private var autoScroller: ScrollCaptureAutoScroller
    private var pendingAutoScroll = false, autoUnchangedSamples = 0
    private var manualOrigin: CGPoint?, dragOrigin = CGPoint.zero
    private var frameDragStartRect = CGRect.zero
    private var frameDragStartToolbarOrigin = CGPoint.zero
    private var lastDragSampleRect = CGRect.zero
    private var lastDragSampleTime: TimeInterval = 0
    private var dragAppendedPixels = false
    private var pendingFinalDragSample = false
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var lastEscapeKeyDownTimestamp: TimeInterval?
    private var popoverWindows: [PopoverWindowReference] = []
    private var screenObserver: NSObjectProtocol?
    private var layoutScheduled = false

    convenience init(region: CaptureMediaRegion, initialImage: CGImage,
                     autoScrollEnvironment: ScrollCaptureAutoScroller.Environment? = nil,
                     capture: @escaping @MainActor () async throws -> CGImage) {
        self.init(region: region, document: ImageDocument(image: initialImage), defaultAxis: .vertical,
                  targetApplication: nil, autoScrollEnvironment: autoScrollEnvironment,
                  captureRegion: { _ in try await capture() })
    }

    init(region: CaptureMediaRegion, document: ImageDocument,
         defaultAxis: ScrollCaptureAxis = .vertical,
         toolbarSkin: CaptureSkin = .system,
         targetApplication: NSRunningApplication? = nil,
         autoScrollEnvironment: ScrollCaptureAutoScroller.Environment? = nil,
         pasteboard: NSPasteboard = .general,
         captureRegion: @escaping @MainActor (CaptureMediaRegion) async throws -> CGImage) {
        self.region = region
        self.initialImage = document.image
        self.pasteboard = pasteboard
        self.axis = defaultAxis
        self.toolbarSkin = toolbarSkin
        self.annotationDocument = document
        self.targetApplication = targetApplication
        self.autoScrollEnvironment = autoScrollEnvironment
        self.captureRegion = captureRegion
        self.autoScroller = ScrollCaptureAutoScroller(region: region, environment: autoScrollEnvironment)
        annotationDocument.$tool.dropFirst().sink { [weak self] tool in
            self?.annotationToolChanged(tool)
        }.store(in: &annotationObservers)
        annotationDocument.objectWillChange.sink { [weak self] _ in
            self?.scheduleOverlayLayout(reposition: false)
        }.store(in: &annotationObservers)
        annotationDocument.onMutation = { [weak self] in self?.updateAnnotatedPreview() }
        updateAnnotatedPreview()
    }

    func updateToolbarSkin(_ skin: CaptureSkin) {
        guard toolbarSkin != skin else { return }
        if let hosting { ToolbarHoverTarget.clear(in: hosting) }
        toolbarSkin = skin
        scheduleOverlayLayout(reposition: false)
    }

    var isActive: Bool { phase != .finished && phase != .cancelled }
    var isCollecting: Bool { phase == .capturing || phase == .paused }
    var canConfigure: Bool { phase == .ready || isCollecting }
    var preview: CGImage? { annotatedPreview ?? snapshot?.thumbnail ?? initialImage }
    var compactDimensions: String {
        "\(snapshot?.width ?? initialImage.width) × \(snapshot?.height ?? initialImage.height)"
    }
    var dimensions: String { "\(compactDimensions) px" }

    func show() {
        guard isActive else { return }
        if panel != nil { focus(); return }
        let outline = MediaCapturePanel(contentRect: region.rect.insetBy(dx: -4, dy: -4),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        outline.title = "InkTray · 长截图边框"
        outline.isOpaque = false; outline.backgroundColor = .clear; outline.hasShadow = false
        outline.ignoresMouseEvents = true; outline.level = .floating; outline.hidesOnDeactivate = false
        outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bView = ScrollCaptureBorderView()
        outline.contentView = bView
        border = outline; borderView = bView; outline.orderFrontRegardless()

        let controls = MediaCapturePanel(contentRect: CGRect(x: 0, y: 0, width: 650, height: 50),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        controls.title = "InkTray · 长截图"
        // Refocusing the annotation canvas must not cover controls dragged into the selection.
        controls.level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        controls.hidesOnDeactivate = false
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controls.isOpaque = false; controls.backgroundColor = .clear; controls.hasShadow = false
        controls.isMovableByWindowBackground = false
        controls.acceptsMouseMovedEvents = true
        let host = CaptureToolbarHost(rootView: ScrollCaptureToolbar(session: self))
        host.sizingOptions = [.intrinsicContentSize]
        controls.contentView = host; panel = controls; hosting = host

        let pPanel = MediaCapturePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        pPanel.title = "InkTray · 长截图预览"; pPanel.level = .floating
        pPanel.hidesOnDeactivate = false; pPanel.ignoresMouseEvents = true
        pPanel.isOpaque = false; pPanel.backgroundColor = .clear; pPanel.hasShadow = false
        pPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let pHost = NSHostingView(rootView: ScrollCapturePreview(session: self))
        pHost.sizingOptions = [.intrinsicContentSize]
        pPanel.contentView = pHost; previewPanel = pPanel; previewHosting = pHost

        let sPanel = MediaCapturePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        sPanel.title = "InkTray · 长截图状态"; sPanel.level = .floating
        sPanel.hidesOnDeactivate = false; sPanel.ignoresMouseEvents = true
        sPanel.isOpaque = false; sPanel.backgroundColor = .clear; sPanel.hasShadow = false
        sPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let sHost = NSHostingView(rootView: ScrollCaptureStatusPill(session: self))
        sHost.sizingOptions = [.intrinsicContentSize]
        sPanel.contentView = sHost; statusPanel = sPanel; statusHosting = sHost

        resizeControls(reposition: true)
        if let targetApplication, !targetApplication.isTerminated,
           targetApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: targetApplication) }
            targetApplication.activate()
            controls.orderFrontRegardless()
        } else {
            controls.makeKeyAndOrderFront(nil)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
            guard let self, let panel else { return event }
            if event.type == .scrollWheel { observeScroll(event); return event }
            return handleControlKeyEvent(event, controlsWindow: panel)
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
            Task { @MainActor [weak self] in
                if event.type == .scrollWheel { self?.observeScroll(event) }
                else { self?.handleGlobalKeyEvent(event) }
            }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive, !self.region.geometryIsCurrent else { return }
                self.pauseWithError("显示器或缩放已变化，已保留当前结果。请完成保存后重新框选。")
                self.scheduleOverlayLayout(reposition: false)
            }
        }
    }

    func focus() { (annotationSurface?.panel ?? panel)?.makeKeyAndOrderFront(nil) }

    func setOverlay(_ overlay: Overlay, isPresented: Bool) {
        if isPresented {
            guard isActive, presentedOverlay != overlay else { return }
            presentedOverlay = overlay
            popoverWindows.removeAll()
        } else if presentedOverlay == overlay {
            presentedOverlay = nil
            popoverWindows.removeAll()
        }
    }

    func registerPopoverWindow(_ window: NSWindow, for overlay: Overlay) {
        guard presentedOverlay == overlay else { return }
        popoverWindows.removeAll { $0.window == nil }
        guard !popoverWindows.contains(where: { $0.window === window }) else { return }
        popoverWindows.append(PopoverWindowReference(window))
    }

    private func handleGlobalKeyEvent(_ event: NSEvent) {
        guard isActive, event.type == .keyDown, presentedOverlay == nil else { return }
        if event.keyCode == 53 {
            guard !event.isARepeat, lastEscapeKeyDownTimestamp != event.timestamp else { return }
            lastEscapeKeyDownTimestamp = event.timestamp
            if isAnnotating { escapeAnnotation() }
            else if autoScrolling { stopAutoScroll(); status = "自动滚动已停止，仍可手动滚动或完成。"; scheduleOverlayLayout(reposition: false) }
            else { cancel() }
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        guard flags.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased() else { return }
        if key == "a", autoScrolling {
            toggleAutoScroll()
        } else if key == "l", autoScrolling {
            pauseOrResume()
        }
    }

    /// One native route handles both the toolbar and its popover windows before
    /// AppKit dismisses a popover. No SwiftUI exit command can then cancel the
    /// session after the popover binding has already become false.
    func handleControlKeyEvent(_ event: NSEvent, controlsWindow: NSWindow) -> NSEvent? {
        guard isActive, event.type == .keyDown, let sourceWindow = event.window else { return event }
        let inControls = sourceWindow === controlsWindow || sourceWindow === annotationSurface?.panel
            || sourceWindow === annotationSurface?.options
        let inPopover = presentedOverlay != nil && popoverWindows.contains { $0.window === sourceWindow }
        guard inControls || inPopover else { return event }
        if event.keyCode == 53 {
            if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            // A released key may return to the source application because these
            // panels do not activate it. A new non-repeat press must still work.
            guard !event.isARepeat, lastEscapeKeyDownTimestamp != event.timestamp else { return nil }
            lastEscapeKeyDownTimestamp = event.timestamp
            if let presentedOverlay { setOverlay(presentedOverlay, isPresented: false) }
            else if isAnnotating { escapeAnnotation() }
            else { cancel() }
            return nil
        }
        // A nonactivating popover can leave the toolbar as the key window.
        // Keep its capture shortcuts inactive until the overlay is dismissed.
        guard inControls, presentedOverlay == nil, !(sourceWindow.firstResponder is NSTextView) else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "z", flags == .command || flags == [.command, .shift] {
            guard isCollecting else { return nil }
            if flags.contains(.shift) { annotationDocument.redo() } else { annotationDocument.undo() }
            return nil
        }
        if flags == .command {
            switch key {
            case "c": requestFinish(action: .copy)
            case "s": requestFinish(action: .save)
            case "t": requestFinish(action: .pin)
            default: return event
            }
            return nil
        }
        guard flags.isEmpty else { return event }
        switch key {
        case "a": toggleAutoScroll()
        case "l": if phase == .ready { start() } else { pauseOrResume() }
        default: return event
        }
        return nil
    }

    func setAxis(_ value: ScrollCaptureAxis) {
        guard value != axis, canConfigure else { return }
        let restart = phase != .ready
        if restart { reset() }
        axis = value; scrollDirection = 1
        if restart { start() }
        scheduleOverlayLayout(reposition: false)
    }

    func setScrollDirection(_ value: Int) {
        scrollDirection = value < 0 ? -1 : 1
        pendingAutoScroll = false; autoUnchangedSamples = 0; autoScroller.resetInterval()
    }

    func togglePreview() {
        showPreview.toggle()
        scheduleOverlayLayout(reposition: false)
    }

    func openAutoScrollSettings() { ScrollCaptureAutoScroller.openAccessibilitySettings() }

    func toggleAutoScroll() {
        guard canConfigure else { return }
        if presentedOverlay == .autoScrollPermission {
            setOverlay(.autoScrollPermission, isPresented: false)
            return
        }
        if autoScrolling {
            stopAutoScroll()
            status = "自动滚动已停止，仍可手动滚动拼接。"
            scheduleOverlayLayout(reposition: false)
            return
        }
        if !autoScroller.hasTarget {
            autoScroller = ScrollCaptureAutoScroller(region: region, environment: autoScrollEnvironment)
        }
        guard autoScroller.hasPermission else {
            autoScrollPermissionRequired = true
            status = "自动滚动需要辅助功能权限；手动滚动拼接可正常使用。"
            setOverlay(.autoScrollPermission, isPresented: true)
            scheduleOverlayLayout(reposition: false)
            return
        }
        guard autoScroller.hasTarget else {
            error = "所选范围内没有可滚动的应用窗口，请重新框选窗口内容。"
            scheduleOverlayLayout(reposition: false)
            return
        }
        autoScrollPermissionRequired = false
        if phase == .ready { start() }
        else if phase == .paused { pauseOrResume() }
        // A stale display can prevent resume. Preserve the error and the off state.
        guard phase == .capturing || phase == .starting else { return }
        autoScrolling = true
        unresolvedFrame = nil
        wheelPixels = 0
        hitScrollBoundary = false
        mismatchWarning = nil
        error = nil
        autoUnchangedSamples = 0
        pendingAutoScroll = false
        autoScroller.resetInterval()
        autoScrollWaitingForPointer = !pointerInsideActiveRegion()
        status = autoScrollWaitingForPointer ? "将鼠标移入框选范围后自动滚动；移出时等待。" : "正在自动滚动并拼接，按 A 或点按钮停止。"
        scheduleOverlayLayout(reposition: false)
    }

    func setAutomatic(_ value: Bool) {
        automatic = value
        if !value {
            invalidateSampling()
            if phase == .capturing { status = "手动模式：滚动并停稳后，点击采集下一段。" }
        } else if phase == .capturing { startAutomaticSampling() }
    }

    func start() {
        guard phase == .ready, !isBusy else { return }
        invalidateSampling(); let token = generation
        phase = .starting; isBusy = true; error = nil; mismatchWarning = nil; hitScrollBoundary = false
        status = "正在准备实时画面…"
        scheduleOverlayLayout(reposition: false)
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try validate(token)
                await waitForTargetApplicationActivationIfNeeded()
                try validate(token)
                let image = try await captureRegion(region)
                try validate(token)
                if !autoScroller.hasTarget {
                    autoScroller = ScrollCaptureAutoScroller(region: region, environment: autoScrollEnvironment)
                }
                let engine = try ScrollCaptureEngine(axis: axis)
                self.engine = engine
                let first = try await engine.begin(image)
                let signature = try await engine.fingerprint(image)
                try validate(token)
                snapshot = first; currentFrameMatched = true; fingerprint = signature
                matchedOrigin = region.rect.origin
                unchangedSamples = 0
                phase = .capturing; isBusy = false
                status = automatic ? "请在框内滚动或按 A 自动滚动，画面会自动拼接。" : "手动模式：滚动并停稳后，点击采集下一段。"
                scheduleOverlayLayout(reposition: false)
                startAutomaticSampling()
            } catch {
                guard token == generation, isActive else { return }
                if let engine { await engine.cancel() }; self.engine = nil
                stopAutoScroll(); phase = .ready; isBusy = false; self.error = localized(error)
                status = "未开始拼接，请调整后重试。"
                scheduleOverlayLayout(reposition: false)
            }
        }
    }

    private func waitForTargetApplicationActivationIfNeeded() async {
        guard let targetApplication, !targetApplication.isTerminated,
              targetApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.16
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApplication.processIdentifier,
              ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func pauseOrResume() {
        if phase == .capturing {
            stopAutoScroll(); invalidateSampling(); phase = .paused; status = "已暂停，可调整页面后继续。"
            scheduleOverlayLayout(reposition: false)
        } else if phase == .paused {
            guard region.geometryIsCurrent else {
                error = "显示器或缩放已变化，请完成保存后重新框选。"; scheduleOverlayLayout(reposition: false); return
            }
            invalidateSampling(); closeAnnotation(); fingerprint = nil
            error = nil; mismatchWarning = nil; hitScrollBoundary = false; phase = .capturing
            status = automatic ? "继续后会重新核对画面与已有内容。" : "手动模式：滚动并停稳后，点击采集下一段。"
            scheduleOverlayLayout(reposition: false)
            startAutomaticSampling()
        }
    }

    func captureNext() {
        guard isCollecting, !isAnnotating, !isBusy, let engine else { return }
        let wasPaused = phase == .paused
        invalidateSampling(); let token = generation
        isBusy = true; error = nil; mismatchWarning = nil
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if token == generation { isBusy = false } }
            do {
                try validate(token)
                let first = try await captureRegion(region), firstSignature = try await engine.fingerprint(first)
                try await Task.sleep(for: .milliseconds(200))
                try validate(token)
                let image = try await captureRegion(region), signature = try await engine.fingerprint(image)
                guard signature.isStable(comparedTo: firstSignature) else {
                    throw ScrollCaptureError.message("画面还在滚动或动画中，请停稳后再试。")
                }
                try validate(token)
                let step = try await register(image, in: region, engine: engine, token: token)
                let current = await engine.snapshot()
                try validate(token)
                snapshot = current; currentFrameMatched = true; fingerprint = signature
                report(step)
                scheduleOverlayLayout(reposition: false)
                if wasPaused { phase = .paused; status += " 当前仍暂停。" }
                else { phase = .capturing; startAutomaticSampling() }
            } catch {
                guard token == generation, isActive else { return }
                pauseWithError(localized(error))
            }
        }
    }

    // MARK: - In-place annotation

    private func annotationToolChanged(_ tool: MarkTool) {
        guard isCollecting else { return }
        if isPickingColor { setPickingColor(false) }
        if tool != .text { annotationDocument.commitPendingText?() }
        beginAnnotation()
    }

    private func beginAnnotation() {
        guard isCollecting, !isAnnotating, !isDraggingSelectionFrame, let engine else { return }
        stopAutoScroll()
        invalidateSampling()
        let token = generation
        phase = .paused
        isAnnotating = true
        isBusy = true
        error = nil
        mismatchWarning = nil
        scheduleOverlayLayout(reposition: false)
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let frame = try await engine.annotationFrame()
                try validate(token)
                snapshot = frame.snapshot
                annotationDocument.replaceBackground(frame.image, shiftingMarksBy: .zero)
                let surface = ScrollCaptureAnnotationSurface(document: annotationDocument,
                    region: region, axis: axis, viewport: frame.snapshot.viewportRect, skin: toolbarSkin,
                    toolbarFrame: { [weak self] in self?.panel?.frame })
                annotationSurface = surface
                annotationViewport = surface.visiblePixels
                surface.onViewportChange = { [weak self] in self?.annotationViewport = $0 }
                if let panel { surface.show(below: panel) }
                if isPickingColor { setPickingColor(true) }
                isBusy = false
                scheduleOverlayLayout(reposition: false)
            } catch {
                guard token == generation, isActive else { return }
                pauseWithError(localized(error))
            }
        }
    }

    func toggleColorPicker() {
        guard isCollecting, !isDraggingSelectionFrame else { return }
        if isPickingColor { setPickingColor(false); return }
        // The tool observer opens the same canvas used by drawing tools.
        annotationDocument.tool = .select
        setPickingColor(true)
    }

    private func setPickingColor(_ enabled: Bool) {
        isPickingColor = enabled
        guard let canvas = annotationSurface?.canvas else { return }
        canvas.pickColor = enabled ? { [weak self] point in self?.sampleColor(at: point) } : nil
        canvas.window?.invalidateCursorRects(for: canvas)
    }

    private func sampleColor(at point: CGPoint) {
        let pixel = CGRect(x: Int(point.x), y: Int(point.y), width: 1, height: 1)
        guard let image = annotationDocument.flattened(in: pixel),
              let color = CapturePixelSampler(image: image).color(atPixelX: 0, y: 0),
              onPickColor?(color) == true else {
            error = "取色失败，请重新点击长图。"
            return
        }
        error = nil
        setPickingColor(false)
    }

    private func escapeAnnotation() {
        if isPickingColor { setPickingColor(false); return }
        if annotationSurface?.canvas.cancelPendingAnnotation() == true { return }
        invalidateSampling()
        closeAnnotation()
        status = "已暂停，标注已保留。"
        scheduleOverlayLayout(reposition: false)
    }

    private func closeAnnotation() {
        guard isAnnotating else { return }
        annotationDocument.commitPendingText?()
        annotationDocument.endLiveAdjustment()
        setPickingColor(false)
        annotationSurface?.close()
        annotationSurface = nil
        annotationViewport = nil
        annotationDocument.tool = .select
        isAnnotating = false
        // Drop the full-resolution composite and every history reference to it
        // while collecting. Mark coordinates stay in stitched image pixels.
        annotationDocument.replaceBackground(initialImage, shiftingMarksBy: .zero)
    }

    private func updateAnnotatedPreview() {
        let marks = annotationDocument.marks
        guard !marks.isEmpty else {
            if annotatedPreview != nil { annotatedPreview = nil }
            return
        }
        let thumbnail = snapshot?.thumbnail ?? initialImage
        let size = CGSize(width: snapshot?.width ?? initialImage.width, height: snapshot?.height ?? initialImage.height)
        annotatedPreview = ImageRenderer.render(image: thumbnail, marks: marks, coordinateSize: size)
    }

    private func outputImage(_ image: CGImage) throws -> CGImage {
        let marks = annotationDocument.marks
        if marks.isEmpty { return image }
        guard let output = ImageRenderer.render(image: image, marks: marks) else {
            throw ScrollCaptureError.message("无法合成长截图标注，请重试。")
        }
        return output
    }

    func requestFinish(action: ScrollCaptureCompletionAction = .preview) {
        guard phase == .capturing || phase == .paused, let engine else { return }
        let copyChangeCount = action == .copy ? pasteboard.changeCount : nil
        let pausedImage = annotationSurface == nil ? nil : annotationDocument.image
        closeAnnotation()
        completionAction = action
        stopAutoScroll(); invalidateSampling(); let token = generation
        phase = .finishing; isBusy = true; error = nil; mismatchWarning = nil; status = "正在生成长图…"
        scheduleOverlayLayout(reposition: false)
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let base: CGImage
                if let pausedImage { base = pausedImage }
                else {
                    let frame = try await engine.annotationFrame()
                    try validateLifecycle(token)
                    snapshot = frame.snapshot
                    base = frame.image
                }
                try validateLifecycle(token)
                let image = try outputImage(base)
                if let copyChangeCount {
                    let data = await Task.detached(priority: .userInitiated) {
                        ImageExport.encoded(image, jpeg: false)
                    }.value
                    try validateLifecycle(token)
                    guard let data else { throw ScrollCaptureError.message("长图编码失败，请重试。") }
                    guard pasteboard.changeCount == copyChangeCount else {
                        throw ScrollCaptureError.message("剪贴板已有新内容，长图已保留，请重新复制。")
                    }
                    pasteboard.clearContents()
                    guard pasteboard.setData(data, forType: .png) else {
                        throw ScrollCaptureError.message("写入剪贴板失败，请重新复制或保存长图。")
                    }
                }
                phase = .finished; isBusy = false; closeControls()
                onFinish?(image)
                await engine.cancel(); self.engine = nil
            } catch {
                guard token == generation, isActive else { return }
                phase = .paused; isBusy = false; self.error = localized(error)
                status = "生成未完成，可信片段仍保留，可重试。"
                scheduleOverlayLayout(reposition: false)
            }
        }
    }

    func reset() {
        guard phase != .finishing, isActive else { return }
        stopAutoScroll(); invalidateSampling()
        let old = engine; engine = nil
        Task { await old?.cancel() }
        closeAnnotation()
        snapshot = nil
        annotationDocument.resetAnnotations(on: initialImage)
        currentFrameMatched = false; error = nil; mismatchWarning = nil
        hitScrollBoundary = false
        fingerprint = nil; unchangedSamples = 0
        phase = .ready; status = "已重新开始，可调整方向。"
        scheduleOverlayLayout(reposition: false)
    }

    func cancel() {
        guard isActive else { return }
        stopAutoScroll(); invalidateSampling(); phase = .cancelled; closeControls()
        let old = engine; engine = nil; Task { await old?.cancel() }
        onCancel?()
    }

    // MARK: - Selection Frame Dragging (Prototype 3)

    func dragSelectionFrame(_ delta: CGPoint, beginning: Bool) {
        guard canConfigure, !isAnnotating else { return }
        if beginning {
            stopAutoScroll()
            frameDragStartRect = region.rect
            frameDragStartToolbarOrigin = panel?.frame.origin ?? .zero
            lastDragSampleRect = region.rect
            lastDragSampleTime = 0
            dragAppendedPixels = false
            pendingFinalDragSample = false
            clearExtendBanner()
            isDraggingSelectionFrame = true
            scheduleOverlayLayout(reposition: false)
            return
        }
        guard isDraggingSelectionFrame else { return }
        let constrainedDelta: CGPoint
        if phase == .ready {
            constrainedDelta = delta
        } else {
            constrainedDelta = axis == .vertical ? CGPoint(x: 0, y: delta.y) : CGPoint(x: delta.x, y: 0)
        }
        let maxOriginX = max(region.screenFrame.minX, region.screenFrame.maxX - frameDragStartRect.width)
        let maxOriginY = max(region.screenFrame.minY, region.screenFrame.maxY - frameDragStartRect.height)
        let nextOrigin = CGPoint(
            x: min(max(region.screenFrame.minX, frameDragStartRect.minX + constrainedDelta.x), maxOriginX),
            y: min(max(region.screenFrame.minY, frameDragStartRect.minY + constrainedDelta.y), maxOriginY)
        )
        let nextRect = CGRect(origin: nextOrigin, size: frameDragStartRect.size)
        let appliedDelta = CGPoint(x: nextRect.minX - frameDragStartRect.minX, y: nextRect.minY - frameDragStartRect.minY)
        region = CaptureMediaRegion(displayID: region.displayID, screenFrame: region.screenFrame, rect: nextRect, scale: region.scale)
        border?.setFrame(region.rect.insetBy(dx: -4, dy: -4), display: true)
        if frameDragStartToolbarOrigin != .zero {
            manualOrigin = CGPoint(x: frameDragStartToolbarOrigin.x + appliedDelta.x,
                                   y: frameDragStartToolbarOrigin.y + appliedDelta.y)
        }
        resizeControls(reposition: false)

        if phase == .capturing, !isBusy {
            let moved = hypot(nextRect.minX - lastDragSampleRect.minX, nextRect.minY - lastDragSampleRect.minY)
            let now = ProcessInfo.processInfo.systemUptime
            if moved >= 6, now - lastDragSampleTime >= 0.08 {
                lastDragSampleRect = nextRect
                lastDragSampleTime = now
                sampleDragFrame()
            }
        }
    }

    func endDragSelectionFrame() {
        guard isDraggingSelectionFrame else { return }
        isDraggingSelectionFrame = false
        autoScroller = ScrollCaptureAutoScroller(region: region, environment: autoScrollEnvironment)
        if phase == .capturing {
            pendingFinalDragSample = true
            sampleDragFrame(isFinal: true)
        } else {
            pendingFinalDragSample = false
            scheduleOverlayLayout(reposition: false)
        }
    }

    private func sampleDragFrame(isFinal: Bool = false) {
        guard phase == .capturing, let engine else {
            pendingFinalDragSample = false
            if isFinal && dragAppendedPixels { markDragExtendCompleted() }
            scheduleOverlayLayout(reposition: false)
            return
        }
        guard !isBusy else { return }
        if isFinal { pendingFinalDragSample = false }
        let token = generation
        let capturedRegion = region
        isBusy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if token == generation {
                    isBusy = false
                    if pendingFinalDragSample && !isDraggingSelectionFrame && phase == .capturing {
                        pendingFinalDragSample = false
                        sampleDragFrame(isFinal: true)
                    }
                }
            }
            do {
                try validate(token)
                let image = try await captureRegion(capturedRegion)
                let signature = try await engine.fingerprint(image)
                try validate(token)
                let step = try await register(image, in: capturedRegion, engine: engine, token: token)
                let current = await engine.snapshot()
                try validate(token)
                snapshot = current; fingerprint = signature; currentFrameMatched = true
                mismatchWarning = nil; error = nil
                if case .appended = step {
                    dragAppendedPixels = true
                    hitScrollBoundary = false
                }
                report(step)
                if (isFinal || !isDraggingSelectionFrame) && dragAppendedPixels && !pendingFinalDragSample {
                    markDragExtendCompleted()
                }
                scheduleOverlayLayout(reposition: false)
            } catch let failure as ScrollCaptureError where failure.isAlignmentFailure {
                guard token == generation, isActive else { return }
                currentFrameMatched = false
                if isFinal {
                    mismatchWarning = failure.localizedDescription
                    if dragAppendedPixels && !pendingFinalDragSample { markDragExtendCompleted() }
                }
                scheduleOverlayLayout(reposition: false)
            } catch {
                guard token == generation, isActive else { return }
                pauseWithError(localized(error))
            }
        }
    }

    private func clearExtendBanner() {
        extendBannerTask?.cancel()
        extendBannerTask = nil
        if dragExtendCompleted { dragExtendCompleted = false }
    }

    private func markDragExtendCompleted() {
        dragExtendCompleted = true
        status = "长图补全了"
        extendBannerTask?.cancel()
        extendBannerTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            guard let self, !Task.isCancelled, isActive else { return }
            self.extendBannerTask = nil
            self.dragExtendCompleted = false
            self.scheduleOverlayLayout(reposition: false)
        }
    }

    // MARK: - Sampling & Auto-Scroll

    private func observeScroll(_ event: NSEvent) {
        guard !autoScrolling, !isDraggingSelectionFrame, phase == .capturing,
              region.rect.contains(NSEvent.mouseLocation) else { return }
        let delta = axis == .vertical ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta.isFinite, delta != 0 else { return }
        unresolvedFrame = nil
        // Trackpads report points. A line-based mouse supplies only direction.
        if event.hasPreciseScrollingDeltas { wheelPixels -= delta * region.scale }
        else { wheelPixels = delta < 0 ? 1 : -1 }
    }

    private func register(_ image: CGImage, in captured: CaptureMediaRegion, engine: ScrollCaptureEngine,
                          token: Int) async throws -> ScrollCaptureStep {
        let origin = captured.rect.origin
        let previous = matchedOrigin ?? origin
        let frameDelta = axis == .vertical ? previous.y - origin.y : origin.x - previous.x
        let observed = wheelPixels
        let wheel = pendingAutoScroll ? CGFloat(autoScroller.lastPostedDisplacement) * captured.scale : observed
        let delta = (frameDelta * captured.scale + wheel).rounded()
        let span = axis == .vertical ? captured.pixelSize.height : captured.pixelSize.width
        let estimate = delta == 0 ? nil : Int(max(-span, min(span, delta)))
        let step = try await engine.accept(image, estimatedMovement: estimate)
        try validate(token)
        matchedOrigin = origin
        wheelPixels -= observed
        unresolvedFrame = nil
        return step
    }

    private func startAutomaticSampling() {
        guard automatic, phase == .capturing, automaticTask == nil else { return }
        let token = generation
        automaticTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while token == generation, phase == .capturing, automatic, !Task.isCancelled {
                let delayMs = isDraggingSelectionFrame || lastSampleWasMoving ? 95 : 135
                do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { break }
                guard token == generation, phase == .capturing, !Task.isCancelled else { break }
                if !isDraggingSelectionFrame {
                    await sampleAutomatically(token)
                }
            }
            if token == generation { automaticTask = nil }
        }
    }

    private func sampleAutomatically(_ token: Int) async {
        guard !isBusy, let engine else { return }
        isBusy = true
        defer {
            if token == generation {
                isBusy = false
                if pendingFinalDragSample && !isDraggingSelectionFrame && phase == .capturing {
                    pendingFinalDragSample = false
                    sampleDragFrame(isFinal: true)
                }
            }
        }
        // A drag can move the selection while the old capture is in flight.
        // Derive the movement estimate from the region that supplied the pixels.
        let capturedRegion = region
        var speculative = false
        do {
            try validate(token)
            let image = try await captureRegion(capturedRegion)
            let signature = try await engine.fingerprint(image)
            try validate(token)
            let stable = fingerprint.map { signature.isStable(comparedTo: $0) } ?? false
            fingerprint = signature
            // Re-evaluating the same unresolved pixels on every timer tick
            // cannot add evidence. A changed frame is always tried immediately.
            if unresolvedFrame?.pixels == signature.pixels { return }
            lastSampleWasMoving = !stable
            if !stable {
                alignmentFailures = 0
                if autoScrolling { status = "等待画面停稳…"; return }
                // Intermediate manual frames can bridge fast scrolls. Ignore
                // transient alignment failures until the content settles.
                speculative = true
            }

            let previous = snapshot
            let step = try await register(image, in: capturedRegion, engine: engine, token: token)
            let current = await engine.snapshot()
            try validate(token)
            let changedState = snapshot?.width != current.width || snapshot?.height != current.height ||
                snapshot?.viewportRect != current.viewportRect || !currentFrameMatched || mismatchWarning != nil || error != nil
            snapshot = current; currentFrameMatched = true; error = nil; mismatchWarning = nil
            if case .appended = step { hitScrollBoundary = false }
            report(step)
            if !autoScrolling, let previous, current.position != previous.position,
               let direction = current.movementDirection { scrollDirection = direction }
            if changedState { scheduleOverlayLayout(reposition: false) }
            if !speculative { advanceAutoScroll(after: step) }
        } catch let failure as ScrollCaptureError where failure.isAlignmentFailure {
            guard token == generation, isActive else { return }
            if speculative { status = "画面滚动中…"; return }
            if case .ambiguous = failure {
                unresolvedFrame = fingerprint
                currentFrameMatched = false
                alignmentFailures = 0
                status = failure.localizedDescription
                mismatchWarning = nil
                if autoScrolling { stopAutoScroll() }
                scheduleOverlayLayout(reposition: false)
                return
            }
            // Keep sampling so scrolling back into overlap recovers automatically.
            // A single ambiguous frame mid-scroll is normal; only warn when it persists.
            alignmentFailures += 1
            let wasMatched = currentFrameMatched
            currentFrameMatched = false
            guard alignmentFailures >= 4 else {
                status = "正在对齐画面…"
                if wasMatched { scheduleOverlayLayout(reposition: false) }
                return
            }
            let changed = wasMatched || mismatchWarning != failure.localizedDescription
            if changed {
                mismatchWarning = failure.localizedDescription
                status = failure.localizedDescription
            }
            if autoScrolling { stopAutoScroll() }
            if changed { scheduleOverlayLayout(reposition: false) }
        } catch {
            guard token == generation, isActive else { return }
            pauseWithError(localized(error))
        }
    }

    private func stopAutoScroll() {
        autoScrolling = false; autoScrollWaitingForPointer = false
        pendingAutoScroll = false; autoUnchangedSamples = 0
        autoScroller.resetInterval()
    }

    private func pointerInsideActiveRegion() -> Bool {
        let point = autoScrollEnvironment?.pointer() ?? NSEvent.mouseLocation
        return region.rect.contains(point)
    }

    private func advanceAutoScroll(after step: ScrollCaptureStep) {
        guard autoScrolling, phase == .capturing else { return }
        if pendingAutoScroll {
            autoUnchangedSamples = step == .unchanged ? autoUnchangedSamples + 1 : 0
            pendingAutoScroll = false
            if autoUnchangedSamples >= 3 {
                stopAutoScroll()
                hitScrollBoundary = true
                status = "未检测到新内容，自动滚动已停止；仍可手动滚动、拖动框边补全或完成。"
                scheduleOverlayLayout(reposition: false)
                return
            }
        }
        let active = region.rect
        switch autoScroller.step(axis: axis, direction: scrollDirection, activeRect: active) {
        case .scrolled:
            autoScrollWaitingForPointer = false
            pendingAutoScroll = true
        case .waiting:
            autoScrollWaitingForPointer = false
        case .waitingForPointer:
            let changed = !autoScrollWaitingForPointer
            autoScrollWaitingForPointer = true
            status = "将鼠标移入框选范围后自动滚动；移出时等待。"
            if changed { scheduleOverlayLayout(reposition: false) }
        case .permissionRequired:
            stopAutoScroll(); autoScrollPermissionRequired = true
            status = "自动滚动需要辅助功能权限；手动滚动拼接可正常使用。"
            setOverlay(.autoScrollPermission, isPresented: true)
            scheduleOverlayLayout(reposition: false)
        case .targetChanged, .targetUnavailable:
            pauseWithError("鼠标下的窗口已变化，已暂停自动滚动并保留长图。请回到原窗口后继续。")
        case .failed:
            pauseWithError("无法发送滚动操作，已暂停并保留当前长图。")
        }
    }

    private func report(_ step: ScrollCaptureStep) {
        alignmentFailures = 0
        switch step {
        case .appended(let pixels):
            unchangedSamples = 0
            status = "已拼接 \(pixels) px 新内容，可继续滚动。"
        case .relocated:
            unchangedSamples = 0
            status = "已回到采集过的区域，没有重复追加。"
        case .unchanged:
            unchangedSamples += 1
            status = unchangedSamples >= 3 ? "尚未检测到新内容，可继续滚动或完成；这不代表已到页面末尾。" : "等待滚动后的稳定画面…"
        }
    }

    private func validate(_ token: Int) throws {
        try validateLifecycle(token)
        guard region.geometryIsCurrent else { throw ScrollCaptureError.message("显示器或缩放已变化，已保留当前结果。请完成保存后重新框选。") }
    }

    private func validateLifecycle(_ token: Int) throws {
        try Task.checkCancellation()
        guard token == generation, isActive else { throw CancellationError() }
    }

    private func localized(_ failure: Error) -> String {
        if failure is CancellationError { return "本次采集已取消，当前结果仍保留。" }
        return failure.localizedDescription
    }

    private func pauseWithError(_ text: String) {
        closeAnnotation()
        stopAutoScroll(); invalidateSampling(); currentFrameMatched = false
        phase = engine == nil ? .ready : .paused; error = text; mismatchWarning = nil
        status = engine == nil ? "请取消后重新框选。" : "已暂停，当前可信结果仍可完成保存。"
        scheduleOverlayLayout(reposition: false)
    }

    private func invalidateSampling() {
        generation += 1
        clearExtendBanner()
        lastSampleWasMoving = false
        automaticTask?.cancel(); automaticTask = nil
        operationTask?.cancel(); operationTask = nil
        pendingFinalDragSample = false
        alignmentFailures = 0
        unresolvedFrame = nil
        wheelPixels = 0
        isBusy = false
    }

    // MARK: - Layout & Overlays

    private func scheduleOverlayLayout(reposition: Bool) {
        guard !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutScheduled = false
            self.resizeControls(reposition: reposition)
        }
    }

    private func resizeControls(reposition: Bool) {
        guard isActive else { return }
        updateBorderAppearance()
        guard let panel, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        panel.setContentSize(size)
        let screen = (region.screen ?? NSScreen.main)?.visibleFrame ?? region.screenFrame
        let area = screen.insetBy(dx: CaptureChromeLayout.margin, dy: CaptureChromeLayout.margin)
        let offset = manualOrigin.map { origin in
            let visible = RecordingToolbarLayout.visibleToolbar(CGRect(origin: origin, size: size), skin: toolbarSkin)
            return CGPoint(x: visible.minX - region.rect.minX, y: visible.minY - region.rect.minY)
        }
        let frames = RecordingToolbarLayout.frames(anchor: region.rect, bounds: screen,
            mainSize: size, optionsSize: annotationSurface?.optionsSize(skin: toolbarSkin),
            toolbarOffset: reposition ? nil : offset, skin: toolbarSkin, scale: region.scale)
        if panel.frame != frames.main { panel.setFrame(frames.main, display: true) }
        annotationSurface?.positionOptions(frames.options)
        var avoidRects = [panel.frame]
        if let options = frames.options { avoidRects.append(options) }
        let previewFrame = positionPreview(in: area, avoiding: panel.frame.union(frames.options ?? .null))
        if let previewFrame { avoidRects.append(previewFrame) }
        positionStatusPill(in: area, avoiding: avoidRects, toolbar: panel.frame)
    }

    private func updateBorderAppearance() {
        guard let borderView else { return }
        let nextColor: NSColor
        if dragExtendCompleted {
            nextColor = NSColor(srgbRed: 0.06, green: 0.76, blue: 0.50, alpha: 1)
        } else if mismatchWarning != nil || error != nil {
            nextColor = .systemOrange
        } else {
            nextColor = .controlAccentColor
        }
        if borderView.accentColor != nextColor {
            borderView.accentColor = nextColor
            borderView.needsDisplay = true
        }
    }

    func dragToolbar(_ delta: CGPoint, beginning: Bool) {
        guard let panel else { return }
        if beginning { dragOrigin = panel.frame.origin }
        // CaptureDragHandle reports downward motion as positive, unlike screen coordinates.
        manualOrigin = CGPoint(x: dragOrigin.x + delta.x, y: dragOrigin.y - delta.y)
        resizeControls(reposition: false)
        manualOrigin = panel.frame.origin
    }

    func resetToolbarPosition() {
        manualOrigin = nil
        resizeControls(reposition: true)
    }

    @discardableResult
    private func positionPreview(in area: CGRect, avoiding toolbar: CGRect) -> CGRect? {
        guard showPreview, let previewPanel, let previewHosting else { previewPanel?.orderOut(nil); return nil }
        let available: CGSize
        if axis == .vertical {
            available = CGSize(width: min(240, max(165, area.width * 0.18)),
                               height: min(area.height - 20, max(380, area.height * 0.82)))
        } else {
            available = CGSize(width: min(area.width - 20, max(380, area.width * 0.82)),
                               height: min(230, max(150, area.height * 0.22)))
        }
        previewHosting.rootView = ScrollCapturePreview(session: self, availableSize: available)
        previewHosting.layoutSubtreeIfNeeded()
        let size = previewHosting.rootView.totalSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            previewPanel.orderOut(nil); return nil
        }

        let rightRoom = area.maxX - (region.rect.maxX + 10)
        let leftRoom = (region.rect.minX - 10) - area.minX
        var x: CGFloat
        var y: CGFloat
        if axis == .horizontal, rightRoom < size.width, leftRoom < size.width {
            // For wide horizontal captures, prefer placing preview cleanly above or below.
            x = min(max(area.minX, region.rect.midX - size.width / 2), area.maxX - size.width)
            let aboveY = region.rect.maxY + 10
            let belowY = region.rect.minY - 10 - size.height
            if aboveY + size.height <= area.maxY && !CGRect(x: x, y: aboveY, width: size.width, height: size.height).intersects(toolbar) {
                y = aboveY
            } else if belowY >= area.minY {
                y = belowY
            } else {
                y = min(max(area.minY, aboveY), area.maxY - size.height)
            }
        } else {
            if rightRoom >= size.width || rightRoom >= leftRoom {
                x = region.rect.maxX + 10
            } else {
                x = region.rect.minX - 10 - size.width
            }
            x = min(max(area.minX, x), max(area.minX, area.maxX - size.width))
            y = min(max(area.minY, region.rect.maxY - size.height + 18), max(area.minY, area.maxY - size.height))
        }

        var frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        if frame.intersects(toolbar), toolbar.maxY + 6 + size.height <= area.maxY {
            frame.origin.y = toolbar.maxY + 6
        } else if frame.intersects(toolbar), toolbar.minY - 6 - size.height >= area.minY {
            frame.origin.y = toolbar.minY - 6 - size.height
        }
        if frame.intersects(toolbar) {
            let xs = [region.rect.maxX + 10, region.rect.minX - 10 - size.width, area.minX, area.maxX - size.width]
            let ys = [frame.minY, area.minY, area.maxY - size.height, toolbar.maxY + 6, toolbar.minY - 6 - size.height]
            let candidates = xs.flatMap { cx in ys.map { cy in CGRect(x: cx, y: cy, width: size.width, height: size.height) } }
                .filter { area.contains($0) && !$0.intersects(toolbar) }
            guard let alternative = candidates.min(by: {
                hypot($0.minX - frame.minX, $0.minY - frame.minY) < hypot($1.minX - frame.minX, $1.minY - frame.minY)
            }) else { previewPanel.orderOut(nil); return nil }
            frame = alternative
        }
        previewPanel.setFrame(frame, display: true)
        if let panel { previewPanel.order(.below, relativeTo: panel.windowNumber) }
        else { previewPanel.orderFrontRegardless() }
        return frame
    }

    private func positionStatusPill(in area: CGRect, avoiding avoidRects: [CGRect], toolbar: CGRect) {
        guard let statusPanel, let statusHosting else { return }
        statusHosting.rootView = ScrollCaptureStatusPill(session: self)
        statusHosting.layoutSubtreeIfNeeded()
        let size = statusHosting.fittingSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            statusPanel.orderOut(nil); return
        }
        let centeredX = min(max(area.minX, region.rect.midX - size.width / 2), max(area.minX, area.maxX - size.width))
        let candidates = [
            CGPoint(x: centeredX, y: region.rect.minY - 4 - size.height),
            CGPoint(x: centeredX, y: region.rect.maxY + 4),
            CGPoint(x: min(max(area.minX, toolbar.minX), max(area.minX, area.maxX - size.width)), y: toolbar.minY - 4 - size.height),
            CGPoint(x: min(max(area.minX, toolbar.minX), max(area.minX, area.maxX - size.width)), y: toolbar.maxY + 4),
            CGPoint(x: area.minX, y: area.maxY - size.height)
        ].map { CGRect(origin: $0, size: size) }

        let chosen = candidates.first { candidate in
            area.contains(candidate) && avoidRects.allSatisfy { !candidate.insetBy(dx: 6, dy: 6).intersects($0.insetBy(dx: 2, dy: 2)) }
        } ?? CGRect(
            x: min(max(area.minX, candidates[1].minX), max(area.minX, area.maxX - size.width)),
            y: min(max(area.minY, candidates[1].minY), max(area.minY, area.maxY - size.height)),
            width: size.width, height: size.height
        )
        statusPanel.setFrame(chosen, display: true)
        if let panel { statusPanel.order(.below, relativeTo: panel.windowNumber) }
        else { statusPanel.orderFrontRegardless() }
    }

    private func closeControls() {
        closeAnnotation()
        presentedOverlay = nil; popoverWindows.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }; keyMonitor = nil
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }; globalKeyMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }; screenObserver = nil
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil; hosting = nil
        previewPanel?.orderOut(nil); previewPanel?.contentView = nil; previewPanel = nil; previewHosting = nil
        statusPanel?.orderOut(nil); statusPanel?.contentView = nil; statusPanel = nil; statusHosting = nil
        border?.orderOut(nil); border?.contentView = nil; border = nil; borderView = nil
    }
}

@MainActor private final class PopoverWindowReference {
    weak var window: NSWindow?
    init(_ window: NSWindow) { self.window = window }
}

@MainActor private final class ScrollCaptureBorderView: NSView {
    var accentColor: NSColor = .controlAccentColor

    override func draw(_ dirtyRect: NSRect) {
        let frame = bounds.insetBy(dx: 2, dy: 2)
        guard frame.width > 4, frame.height > 4 else { return }

        accentColor.withAlphaComponent(0.92).setStroke()
        let border = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        border.lineWidth = 1.5
        border.stroke()

        // Crisp corner L-brackets matching Prototype 1.
        let arm = min(14, min(frame.width, frame.height) * 0.28)
        let bracket = NSBezierPath()
        bracket.lineWidth = 3
        bracket.lineCapStyle = .round
        bracket.lineJoinStyle = .round

        // Bottom-left
        bracket.move(to: CGPoint(x: frame.minX, y: frame.minY + arm))
        bracket.line(to: CGPoint(x: frame.minX, y: frame.minY))
        bracket.line(to: CGPoint(x: frame.minX + arm, y: frame.minY))
        // Bottom-right
        bracket.move(to: CGPoint(x: frame.maxX - arm, y: frame.minY))
        bracket.line(to: CGPoint(x: frame.maxX, y: frame.minY))
        bracket.line(to: CGPoint(x: frame.maxX, y: frame.minY + arm))
        // Top-right
        bracket.move(to: CGPoint(x: frame.maxX, y: frame.maxY - arm))
        bracket.line(to: CGPoint(x: frame.maxX, y: frame.maxY))
        bracket.line(to: CGPoint(x: frame.maxX - arm, y: frame.maxY))
        // Top-left
        bracket.move(to: CGPoint(x: frame.minX + arm, y: frame.maxY))
        bracket.line(to: CGPoint(x: frame.minX, y: frame.maxY))
        bracket.line(to: CGPoint(x: frame.minX, y: frame.maxY - arm))

        accentColor.setStroke()
        bracket.stroke()
    }
}
