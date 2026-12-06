import AppKit
import SwiftUI
import Combine

enum ScrollCaptureCompletionAction { case preview, edit, pin, save, copy, ocr }

@MainActor final class ScrollCaptureSession: ObservableObject {
    enum Phase: Equatable { case ready, starting, capturing, paused, finishing, finished, cancelled }
    enum Overlay: Equatable { case crop, axis, autoScrollPermission }

    @Published private(set) var phase = Phase.ready
    @Published private(set) var toolbarSkin: CaptureSkin
    @Published private(set) var presentedOverlay: Overlay?
    @Published private(set) var axis: ScrollCaptureAxis
    @Published private(set) var insets = ScrollCaptureInsets()
    @Published private(set) var automatic = true
    @Published private(set) var isBusy = false
    @Published private(set) var snapshot: ScrollCaptureSnapshot?
    @Published private(set) var currentFrameMatched = false
    @Published private(set) var scrollDirection = 1
    @Published private(set) var autoScrolling = false
    @Published private(set) var autoScrollWaitingForPointer = false
    @Published private(set) var automaticCrop: Bool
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
    private let captureRegion: @MainActor (CaptureMediaRegion) async throws -> CGImage
    private let autoScrollEnvironment: ScrollCaptureAutoScroller.Environment?
    private weak var targetApplication: NSRunningApplication?
    private var engine: ScrollCaptureEngine?
    private var automaticTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?
    private var extendBannerTask: Task<Void, Never>?
    private var generation = 0
    private var fingerprint: ScrollCaptureFingerprint?
    private var stableSamples = 0, movingSamples = 0, unchangedSamples = 0, alignmentFailures = 0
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
        self.init(region: region, initialImage: initialImage, defaultAxis: .vertical, automaticCrop: false,
                  targetApplication: nil, autoScrollEnvironment: autoScrollEnvironment,
                  captureRegion: { _ in try await capture() })
    }

    init(region: CaptureMediaRegion, initialImage: CGImage,
         defaultAxis: ScrollCaptureAxis = .vertical,
         toolbarSkin: CaptureSkin = .system,
         automaticCrop: Bool = false,
         targetApplication: NSRunningApplication? = nil,
         autoScrollEnvironment: ScrollCaptureAutoScroller.Environment? = nil,
         captureRegion: @escaping @MainActor (CaptureMediaRegion) async throws -> CGImage) {
        self.region = region
        self.initialImage = initialImage
        self.axis = defaultAxis
        self.toolbarSkin = toolbarSkin
        self.automaticCrop = automaticCrop
        self.targetApplication = targetApplication
        self.autoScrollEnvironment = autoScrollEnvironment
        self.captureRegion = captureRegion
        self.autoScroller = ScrollCaptureAutoScroller(region: region, environment: autoScrollEnvironment)
    }

    func updateToolbarSkin(_ skin: CaptureSkin) {
        guard toolbarSkin != skin else { return }
        toolbarSkin = skin
        scheduleOverlayLayout(reposition: false)
    }

    var isActive: Bool { phase != .finished && phase != .cancelled }
    var preview: CGImage? { snapshot?.thumbnail ?? (try? insets.crop(initialImage)) }
    var compactDimensions: String {
        if let snapshot { return "\(snapshot.width) × \(snapshot.height)" }
        if let image = try? insets.crop(initialImage) { return "\(image.width) × \(image.height)" }
        return "0 × 0"
    }
    var dimensions: String {
        if let snapshot { return "\(snapshot.width) × \(snapshot.height) px" }
        if let image = try? insets.crop(initialImage) { return "\(image.width) × \(image.height) px" }
        return "请调整固定边缘裁切"
    }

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
        controls.level = .floating; controls.hidesOnDeactivate = false
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controls.isOpaque = false; controls.backgroundColor = .clear; controls.hasShadow = false
        controls.isMovableByWindowBackground = false
        let host = NSHostingView(rootView: ScrollCaptureToolbar(session: self))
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

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel else { return event }
            return handleControlKeyEvent(event, controlsWindow: panel)
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleGlobalKeyEvent(event) }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive, !self.region.geometryIsCurrent else { return }
                self.pauseWithError("显示器或缩放已变化，已保留当前结果。请完成保存后重新框选。")
                self.scheduleOverlayLayout(reposition: false)
            }
        }
    }

    func focus() { panel?.makeKeyAndOrderFront(nil) }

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

    func toggleOverlay(_ overlay: Overlay) { setOverlay(overlay, isPresented: presentedOverlay != overlay) }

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
            if autoScrolling { stopAutoScroll(); status = "自动滚动已停止，仍可手动滚动或完成。"; scheduleOverlayLayout(reposition: false) }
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
        let inControls = sourceWindow === controlsWindow
        let inPopover = presentedOverlay != nil && popoverWindows.contains { $0.window === sourceWindow }
        guard inControls || inPopover else { return event }
        if event.keyCode == 53 {
            if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            // A released key may return to the source application because these
            // panels do not activate it. A new non-repeat press must still work.
            guard !event.isARepeat, lastEscapeKeyDownTimestamp != event.timestamp else { return nil }
            lastEscapeKeyDownTimestamp = event.timestamp
            if let presentedOverlay { setOverlay(presentedOverlay, isPresented: false) }
            else { cancel() }
            return nil
        }
        guard inControls, !(event.window?.firstResponder is NSTextView) else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased()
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
        case "j": cropBeforeCurrent()
        case "k": cropAfterCurrent()
        case "e": requestFinish(action: .edit)
        default: return event
        }
        return nil
    }

    func setAxis(_ value: ScrollCaptureAxis) {
        guard value != axis, ![.starting, .finishing, .finished, .cancelled].contains(phase) else { return }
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

    func setAutomaticCrop(_ value: Bool) { automaticCrop = value }

    func togglePreview() {
        showPreview.toggle()
        scheduleOverlayLayout(reposition: false)
    }

    func openAutoScrollSettings() { ScrollCaptureAutoScroller.openAccessibilitySettings() }

    func toggleAutoScroll() {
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
        setOverlay(.autoScrollPermission, isPresented: false)
        autoScrolling = true
        hitScrollBoundary = false
        mismatchWarning = nil
        error = nil
        autoUnchangedSamples = 0
        pendingAutoScroll = false
        autoScroller.resetInterval()
        autoScrollWaitingForPointer = !pointerInsideActiveRegion()
        if phase == .ready { start() }
        else if phase == .paused { pauseOrResume() }
        status = autoScrollWaitingForPointer ? "将鼠标移入框选范围后自动滚动；移出时等待。" : "正在自动滚动并拼接，按 A 或点按钮停止。"
        scheduleOverlayLayout(reposition: false)
    }

    func setInset(_ key: WritableKeyPath<ScrollCaptureInsets, Int>, value: Int) {
        if phase == .ready { insets[keyPath: key] = max(0, value); scheduleOverlayLayout(reposition: false) }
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
                let engine = try ScrollCaptureEngine(axis: axis, insets: insets)
                self.engine = engine
                let first = try await engine.begin(image)
                let signature = try await engine.fingerprint(image)
                try validate(token)
                snapshot = first; currentFrameMatched = true; fingerprint = signature
                stableSamples = 0; movingSamples = 0; unchangedSamples = 0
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
            invalidateSampling(); fingerprint = nil; stableSamples = 0; movingSamples = 0
            error = nil; mismatchWarning = nil; hitScrollBoundary = false; phase = .capturing
            status = automatic ? "继续后会重新核对画面与已有内容。" : "手动模式：滚动并停稳后，点击采集下一段。"
            scheduleOverlayLayout(reposition: false)
            startAutomaticSampling()
        }
    }

    func captureNext() {
        guard phase == .capturing || phase == .paused, !isBusy, let engine else { return }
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
                let step = try await engine.accept(image)
                let current = await engine.snapshot()
                try validate(token)
                snapshot = current; currentFrameMatched = true; fingerprint = signature; stableSamples = 1; movingSamples = 0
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

    func undo() {
        guard (phase == .capturing || phase == .paused), snapshot?.canUndo == true, let engine else { return }
        stopAutoScroll(); invalidateSampling(); let token = generation
        phase = .paused; isBusy = true; error = nil; mismatchWarning = nil
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if token == generation { isBusy = false } }
            do {
                let current = try await engine.undo()
                try validateLifecycle(token)
                snapshot = current; currentFrameMatched = false; fingerprint = nil
                status = "已撤销上一段；调整页面位置后继续，避免立即采回相同内容。"
                scheduleOverlayLayout(reposition: false)
            } catch {
                if token == generation { self.error = localized(error); scheduleOverlayLayout(reposition: false) }
            }
        }
    }

    func cropBeforeCurrent() { cropCurrent(before: true) }
    func cropAfterCurrent() { cropCurrent(before: false) }

    private func cropCurrent(before: Bool) {
        guard [.capturing, .paused].contains(phase), !isBusy, let engine else { return }
        stopAutoScroll(); invalidateSampling(); let token = generation
        phase = .paused; isBusy = true; error = nil; mismatchWarning = nil
        status = "正在核对当前画面并裁剪…"
        scheduleOverlayLayout(reposition: false)
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if token == generation { isBusy = false } }
            do {
                // Match the live viewport at the click, rather than cropping at
                // a stale preview position from before the most recent scroll.
                try validate(token)
                let first = try await captureRegion(region), signature = try await engine.fingerprint(first)
                try await Task.sleep(for: .milliseconds(200))
                try validate(token)
                let image = try await captureRegion(region)
                let latestSignature = try await engine.fingerprint(image)
                guard latestSignature.isStable(comparedTo: signature) else {
                    throw ScrollCaptureError.message("画面仍在滚动，请停稳后再裁剪。")
                }
                _ = try await engine.accept(image)
                let result = try await (before ? engine.cropBeforeCurrent() : engine.cropAfterCurrent())
                try validateLifecycle(token)
                snapshot = result; currentFrameMatched = true; fingerprint = latestSignature
                status = before ? "已裁掉当前画面之前的内容，当前暂停。" : "已裁掉当前画面之后的内容，当前暂停。"
                scheduleOverlayLayout(reposition: false)
            } catch {
                guard token == generation, isActive else { return }
                currentFrameMatched = false; self.error = localized(error)
                status = "裁剪未完成，已有内容仍保留。"
                scheduleOverlayLayout(reposition: false)
            }
        }
    }

    func requestFinish(action: ScrollCaptureCompletionAction = .preview) {
        guard phase == .capturing || phase == .paused, let engine else { return }
        completionAction = action
        stopAutoScroll(); invalidateSampling(); let token = generation
        phase = .finishing; isBusy = true; error = nil; mismatchWarning = nil; status = "正在生成长图…"
        scheduleOverlayLayout(reposition: false)
        operationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let image = try await engine.finish()
                try validateLifecycle(token)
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
        snapshot = nil; currentFrameMatched = false; error = nil; mismatchWarning = nil
        hitScrollBoundary = false; dragExtendCompleted = false
        fingerprint = nil; stableSamples = 0; movingSamples = 0; unchangedSamples = 0
        phase = .ready; status = "已重新开始，可调整方向及固定边缘裁切。"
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
        guard isActive, phase == .ready || phase == .capturing || phase == .paused else { return }
        if beginning {
            stopAutoScroll()
            frameDragStartRect = region.rect
            frameDragStartToolbarOrigin = panel?.frame.origin ?? .zero
            lastDragSampleRect = region.rect
            lastDragSampleTime = 0
            dragAppendedPixels = false
            pendingFinalDragSample = false
            dragExtendCompleted = false
            isDraggingSelectionFrame = true
            extendBannerTask?.cancel(); extendBannerTask = nil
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
                let step = try await engine.accept(image)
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

    private func markDragExtendCompleted() {
        dragExtendCompleted = true
        status = "长图补全了"
        extendBannerTask?.cancel()
        let token = generation
        extendBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard let self, token == generation, isActive else { return }
            self.dragExtendCompleted = false
            self.scheduleOverlayLayout(reposition: false)
        }
    }

    // MARK: - Sampling & Auto-Scroll

    private func startAutomaticSampling() {
        guard automatic, phase == .capturing, automaticTask == nil else { return }
        let token = generation
        automaticTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while token == generation, phase == .capturing, automatic, !Task.isCancelled {
                let delayMs = isDraggingSelectionFrame ? 95 : (movingSamples > 0 ? 95 : 135)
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
        do {
            try validate(token)
            let image = try await captureRegion(region)
            let signature = try await engine.fingerprint(image)
            try validate(token)
            let stable = fingerprint.map { signature.isStable(comparedTo: $0) } ?? false
            fingerprint = signature
            stableSamples = stable ? stableSamples + 1 : 0
            movingSamples = stable ? 0 : movingSamples + 1

            if !stable {
                // During manual scrolling, attempt intermediate speculative stitching
                // so fast continuous scrolling does not skip past the overlap window.
                if !autoScrolling, movingSamples >= 1 {
                    await attemptSpeculativeMidScroll(image: image, signature: signature, engine: engine, token: token)
                } else {
                    status = "等待画面停稳…"
                }
                return
            }

            let previous = snapshot
            let step = try await engine.accept(image)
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
            advanceAutoScroll(after: step)
        } catch let failure as ScrollCaptureError where failure.isAlignmentFailure {
            guard token == generation, isActive else { return }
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
            mismatchWarning = failure.localizedDescription
            status = failure.localizedDescription
            if autoScrolling { stopAutoScroll() }
            if changed { scheduleOverlayLayout(reposition: false) }
        } catch {
            guard token == generation, isActive else { return }
            pauseWithError(localized(error))
        }
    }

    private func attemptSpeculativeMidScroll(image: CGImage, signature: ScrollCaptureFingerprint,
                                             engine: ScrollCaptureEngine, token: Int) async {
        do {
            let previous = snapshot
            let step = try await engine.accept(image)
            let current = await engine.snapshot()
            try validate(token)
            snapshot = current; currentFrameMatched = true; error = nil; mismatchWarning = nil
            if case .appended = step { hitScrollBoundary = false }
            report(step)
            if let previous, current.position != previous.position, let direction = current.movementDirection {
                scrollDirection = direction
            }
            scheduleOverlayLayout(reposition: false)
        } catch let failure as ScrollCaptureError where failure.isAlignmentFailure {
            guard token == generation, isActive else { return }
            status = "画面滚动中…"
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

    private func activeAutoScrollRect() -> CGRect {
        CGRect(x: region.rect.minX + CGFloat(insets.left) / region.scale,
               y: region.rect.minY + CGFloat(insets.bottom) / region.scale,
               width: region.rect.width - CGFloat(insets.left + insets.right) / region.scale,
               height: region.rect.height - CGFloat(insets.top + insets.bottom) / region.scale)
    }

    private func pointerInsideActiveRegion() -> Bool {
        let point = autoScrollEnvironment?.pointer() ?? NSEvent.mouseLocation
        return activeAutoScrollRect().contains(point)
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
        let active = activeAutoScrollRect()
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
            status = automaticCrop ? "往回滚，已自动对齐当前位置。" : "已回到采集过的区域，没有重复追加。"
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
        stopAutoScroll(); invalidateSampling(); currentFrameMatched = false
        phase = engine == nil ? .ready : .paused; error = text; mismatchWarning = nil
        status = engine == nil ? "请取消后重新框选。" : "已暂停，当前可信结果仍可完成保存。"
        scheduleOverlayLayout(reposition: false)
    }

    private func invalidateSampling() {
        generation += 1
        automaticTask?.cancel(); automaticTask = nil
        operationTask?.cancel(); operationTask = nil
        pendingFinalDragSample = false
        alignmentFailures = 0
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
        // The panel includes clear space around the glass. Anchor and clamp the visible plate.
        let dx = toolbarSkin == .glass ? CaptureChromeLayout.glassExpansionInset : 0
        let dy = toolbarSkin == .glass ? CaptureChromeLayout.glassVerticalInset : 0
        let panelArea = area.insetBy(dx: -dx, dy: -dy)
        let gap = CaptureChromeLayout.selectionGap
        var origin = manualOrigin ?? panel.frame.origin
        if reposition || manualOrigin == nil {
            origin.x = region.rect.maxX - panel.frame.width + dx
            origin.y = region.rect.minY - gap - panel.frame.height + dy
            if origin.y < panelArea.minY { origin.y = region.rect.maxY + gap - dy }
        }
        origin.x = min(max(panelArea.minX, origin.x), max(panelArea.minX, panelArea.maxX - panel.frame.width))
        origin.y = min(max(panelArea.minY, origin.y), max(panelArea.minY, panelArea.maxY - panel.frame.height))
        panel.setFrameOrigin(origin)
        let previewFrame = positionPreview(in: area, avoiding: panel.frame)
        var avoidRects = [panel.frame]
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
        manualOrigin = CGPoint(x: dragOrigin.x + delta.x, y: dragOrigin.y + delta.y)
        resizeControls(reposition: false)
        manualOrigin = panel.frame.origin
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
        presentedOverlay = nil; popoverWindows.removeAll()
        extendBannerTask?.cancel(); extendBannerTask = nil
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
