import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// Owns the recording controls, outline, preview and export flow. RecordingSession
/// remains the authority for capture state, timestamps and encoded output.
@MainActor final class RecordingController: NSObject, ObservableObject, NSWindowDelegate {
    let region: CaptureMediaRegion
    let session = RecordingSession()
    private(set) var annotationDocument: ImageDocument?
    @Published var options: RecordingOptions {
        didSet { scheduleToolbarLayout() }
    }
    @Published var countdownSeconds = 0 {
        didSet { scheduleToolbarLayout() }
    }
    @Published private(set) var countdownRemaining: Int?
    @Published private(set) var isWorking = false
    @Published private(set) var isSaving = false
    @Published private(set) var isCopying = false
    @Published private(set) var didCopy = false
    @Published private(set) var notice: String? {
        didSet { scheduleToolbarLayout() }
    }
    @Published private(set) var savedURL: URL?
    @Published private(set) var isPinned = false
    @Published private(set) var isSelectedPin = false
    @Published private(set) var pinAppearance: PinAppearance
    @Published private(set) var toolbarSkin: CaptureSkin
    @Published var selectionColor = CaptureSelectionBorder.defaultHex
    weak var shortcuts: GlobalShortcuts?
    var onClose: (() -> Void)?
    var onReselect: (() -> Void)?
    var onPin: (() -> Void)?
    var shouldConfirmClose: () -> Bool = { true }
    var disableCloseConfirmation: () -> Void = {}
    var shouldConfirmDiscard: () -> Bool = { true }
    var disableDiscardConfirmation: () -> Void = {}

    private var panel: RecordingControlPanel?
    private var outline: MediaCapturePanel?
    private var outlineView: RecordingOutlineView?
    private var annotationPanel: RecordingControlPanel?
    private var annotationOptionsPanel: RecordingControlPanel?
    private var annotationCanvas: RecordingAnnotationCanvas?
    private var previewPanel: RecordingControlPanel?
    private var playback: RecordingPlayback?
    private var savePanel: NSSavePanel?
    private var subscriptions = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var localCountdownMonitor: Any?
    private var globalCountdownMonitor: Any?
    private var operation: Task<Void, Never>?
    private var keepTemporaryExport = false
    private var isClosed = false
    private var dragOrigin = CGPoint.zero
    private var toolbarOffset: CGPoint?
    private var toolbarLayoutPending = false

    init(region: CaptureMediaRegion, annotationDocument: ImageDocument, options: RecordingOptions = RecordingOptions(),
         pinAppearance: PinAppearance = PinAppearance(), toolbarSkin: CaptureSkin = .system) {
        self.region = region; self.options = options; self.annotationDocument = annotationDocument
        self.pinAppearance = pinAppearance.normalized
        self.toolbarSkin = toolbarSkin
        super.init()
        session.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        session.$state.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updatePresentation() }
        }.store(in: &subscriptions)
        annotationDocument.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateAnnotationPanels()
        }.store(in: &subscriptions)
        session.onAnnotationPreview = { [weak self] preview in self?.annotationCanvas?.showEffects(preview) }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenChanged() }
        }
    }

    deinit {
        operation?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let localCountdownMonitor { NSEvent.removeMonitor(localCountdownMonitor) }
        if let globalCountdownMonitor { NSEvent.removeMonitor(globalCountdownMonitor) }
    }

    var hasUnsavedArtifact: Bool { session.artifact != nil && savedURL == nil }
    var isExporting: Bool { isSaving || isCopying }
    var hasActiveRecording: Bool {
        countdownRemaining != nil || [.starting, .recording, .paused, .finalizing].contains(session.state)
    }
    var canConfigure: Bool {
        !isWorking && !isSaving && countdownRemaining == nil && session.artifact == nil && [.ready, .failed].contains(session.state)
    }
    var canAnnotate: Bool { session.state == .recording || session.state == .paused }
    var canStart: Bool { canConfigure && region.geometryIsCurrent && outputValidationMessage == nil }
    var effectiveOptions: RecordingOptions {
        var value = options
        if value.format == .gif { value.systemAudio = false; value.microphone = false }
        return value
    }
    var outputValidationMessage: String? {
        do { _ = try effectiveOptions.encodedPixelSize(for: region.pixelSize); return nil }
        catch { return error.localizedDescription }
    }

    func show() {
        guard !isClosed else { return }
        if let artifact = session.artifact {
            showPreview(artifact)
            return
        }
        if panel == nil {
            let panel = makeControlPanel(title: "InkTray 录制")
            panel.contentView = toolbarHost(RecordingToolbarView(controller: self))
            self.panel = panel
            makeOutline()
            makeAnnotationPanels()
        }
        positionPanel(); updateOutline()
        if countdownRemaining == nil { panel?.makeKeyAndOrderFront(nil) }
    }

    func focus() { show() }

    func ownsPreview(_ window: NSWindow?) -> Bool {
        guard let window, let previewPanel else { return false }
        return window === previewPanel || window === panel
    }

    func start() {
        guard canStart, operation == nil else { return }
        notice = nil; isWorking = true
        let settings = effectiveOptions
        let delay = [0, 3, 5].contains(countdownSeconds) ? countdownSeconds : 0
        if delay > 0 { setCountdown(delay) }
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { operation = nil; isWorking = false; positionPanel() }
            do {
                if delay > 0 {
                    for remaining in stride(from: delay, through: 1, by: -1) {
                        try Task.checkCancellation()
                        setCountdown(remaining)
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                try Task.checkCancellation()
                setCountdown(nil)
                guard region.geometryIsCurrent else { throw RecordingFailure("显示器或缩放已变化，请重新选择录制范围。") }
                let outputSize = try settings.contentPixelSize(for: region.pixelSize)
                guard let annotationCanvas else { throw RecordingFailure("录制标注画布尚未就绪，请重新框选。") }
                let initialAnnotations = try annotationCanvas.configure(outputSize: outputSize)
                try await session.start(region: region, options: settings,
                                        initialAnnotations: initialAnnotations,
                                        excludingWindowIDs: ScreenCaptureService.mediaExcludedWindowIDs())
            } catch is CancellationError {
                setCountdown(nil)
            } catch {
                setCountdown(nil)
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            updateOutline()
        }
    }

    func cancelCountdown() {
        guard countdownRemaining != nil else { return }
        operation?.cancel(); setCountdown(nil)
    }

    private func setCountdown(_ remaining: Int?) {
        let wasCounting = countdownRemaining != nil
        countdownRemaining = remaining
        if remaining != nil, !wasCounting {
            localCountdownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self, self.countdownRemaining != nil else { return event }
                self.cancelCountdown()
                return nil
            }
            globalCountdownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                Task { @MainActor [weak self] in self?.cancelCountdown() }
            }
        } else if remaining == nil {
            removeCountdownMonitors()
        }
        updateOutline()
    }

    private func removeCountdownMonitors() {
        if let localCountdownMonitor { NSEvent.removeMonitor(localCountdownMonitor); self.localCountdownMonitor = nil }
        if let globalCountdownMonitor { NSEvent.removeMonitor(globalCountdownMonitor); self.globalCountdownMonitor = nil }
    }

    func clearAnnotations() {
        guard canAnnotate, !isWorking else { return }
        annotationCanvas?.clearAnnotations()
    }

    func pauseOrResume() {
        guard !isWorking, [.recording, .paused].contains(session.state) else { return }
        isWorking = true
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            if session.state == .recording { await session.pause() }
            else if session.state == .paused { await session.resume() }
            operation = nil; isWorking = false; updateOutline(); positionPanel()
        }
    }

    func requestStop() {
        if countdownRemaining != nil { cancelCountdown(); return }
        if session.state == .starting { cancelPreparationAndClose(); return }
        guard [.recording, .paused].contains(session.state), !isWorking else { focus(); return }
        isWorking = true
        annotationCanvas?.commitText()
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            do { _ = try await session.stop() }
            catch { notice = error.localizedDescription }
            operation = nil; isWorking = false; updatePresentation()
        }
    }

    func handleEscape() {
        if countdownRemaining != nil { cancelCountdown() }
        else if canAnnotate, annotationCanvas?.escape() == true { return }
        else { closeSafely() }
    }

    func closeSafely() {
        guard !isClosed, !isExporting, previewDialogHost?.attachedSheet == nil else { return }
        if countdownRemaining != nil { cancelCountdown(); closePanels(); return }
        if [.recording, .paused].contains(session.state) { requestStop(); return }
        if session.state == .starting { cancelPreparationAndClose(); return }
        if session.state == .finalizing || isWorking { focus(); return }
        if let artifact = session.artifact, hasUnsavedArtifact ? shouldConfirmDiscard() : shouldConfirmClose() {
            if previewPanel == nil { showPreview(artifact) }
            if let host = previewDialogHost { confirmClosingPreview(host) }
            return
        }
        closePanels()
    }

    func closeForApplicationTermination() { closePanels() }

    func reselect() {
        guard canConfigure else { return }
        let callback = onReselect
        closePanels()
        callback?()
    }

    func pinPreview() {
        guard let previewPanel, !isPinned, !isExporting, panel?.attachedSheet == nil else { return }
        if playback?.isPlaying == true { playback?.toggle() }
        isPinned = true
        panel?.orderOut(nil)
        previewPanel.makeKeyAndOrderFront(nil)
        syncPinSelection(for: previewPanel)
        onPin?()
    }

    func updateToolbarSkin(_ skin: CaptureSkin) {
        guard toolbarSkin != skin else { return }
        toolbarSkin = skin
        panel?.contentView?.needsDisplay = true
        if let host = annotationOptionsPanel?.contentView as? NSHostingView<CaptureAnnotationOptionsView> {
            host.rootView.skinOverride = skin
            host.needsDisplay = true
        }
        scheduleToolbarLayout()
    }

    func updatePinAppearance(_ appearance: PinAppearance) {
        let normalized = appearance.normalized
        if pinAppearance != normalized {
            pinAppearance = normalized
            previewPanel?.hasShadow = normalized.shadowEnabled
        }
    }

    private func syncPinSelection(for window: NSWindow?) {
        guard let window, window === previewPanel else { return }
        let selected = isPinned && !isClosed && window.isKeyWindow
        if isSelectedPin != selected { isSelectedPin = selected }
    }

    private var previewDialogHost: NSWindow? { isPinned ? previewPanel : panel }

    @objc func saveArtifact() { presentArtifactSavePanel(returningFocus: DialogFocus()) }

    private func presentArtifactSavePanel(returningFocus focus: DialogFocus, onSaved: (() -> Void)? = nil) {
        guard let artifact = session.artifact, let host = previewDialogHost,
              previewPanel != nil, host.attachedSheet == nil, !isExporting, !isClosed else {
            focus.restore()
            return
        }
        isSaving = true; notice = nil
        let save = NSSavePanel()
        save.allowedContentTypes = [artifact.format == .mp4 ? .mpeg4Movie : .gif]
        save.canCreateDirectories = true; save.isExtensionHidden = false
        save.title = "保存录制"; save.prompt = "保存"
        save.nameFieldStringValue = defaultFilename(for: artifact)
        savePanel = save
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak save] response in
            focus.restore()
            guard let self else { return }
            let destination = save?.url
            self.savePanel = nil
            guard response == .OK, let destination else {
                self.isSaving = false
                return
            }
            Task { @MainActor in
                do {
                    let source = artifact.url
                    try await Task.detached(priority: .userInitiated) { try Self.export(source, to: destination) }.value
                    self.savedURL = destination; self.isSaving = false
                    // Keep the preview source until the player closes. An export
                    // explicitly placed beside it must survive cleanup as well.
                    let sourceFolder = artifact.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path + "/"
                    if destination.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(sourceFolder) {
                        self.keepTemporaryExport = true
                    }
                    onSaved?()
                } catch {
                    self.isSaving = false
                    self.showArtifactError("保存录制失败。\(error.localizedDescription)")
                }
            }
        }
        save.beginSheetModal(for: host, completionHandler: completion)
    }

    @objc func copyArtifact() {
        guard let artifact = session.artifact, previewPanel != nil,
              previewDialogHost?.attachedSheet == nil, !isExporting, !isClosed else { return }
        isCopying = true; notice = nil
        let filename = defaultFilename(for: artifact)
        let source = artifact.url
        Task { @MainActor in
            defer { isCopying = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) { try RecordingClipboard.stage(source, named: filename) }.value
                try RecordingClipboard.publish(file)
                didCopy = true
            } catch {
                showArtifactError("无法复制录制。\(error.localizedDescription)")
            }
        }
    }

    private func showArtifactError(_ message: String) {
        let returnFocus = DialogFocus()
        notice = message
        focus()
        if isPinned, let host = previewDialogHost, host.attachedSheet == nil {
            let alert = NSAlert(); alert.messageText = message
            alert.beginSheetModal(for: host) { _ in returnFocus.restore() }
        }
    }

    private func defaultFilename(for artifact: RecordingArtifact) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "InkTray 录制-\(formatter.string(from: Date())).\(artifact.format.fileExtension)"
    }

    var isPreviewPlaying: Bool { playback?.isPlaying == true }
    @objc func togglePreviewPlayback() { playback?.toggle() }
    @objc private func deletePinnedPreview() { closeSafely() }

    func makePinnedMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let actions: [(String, Selector, String)] = [
            (isPreviewPlaying ? "暂停" : "播放", #selector(togglePreviewPlayback), ""),
            ("保存", #selector(saveArtifact), "s"),
            ("复制", #selector(copyArtifact), "c"),
            ("删除", #selector(deletePinnedPreview), "")
        ]
        for (title, action, key) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self; item.isEnabled = !isExporting
            menu.addItem(item)
        }
        return menu
    }

    func dragToolbar(_ delta: CGPoint, beginning: Bool) {
        guard let panel else { return }
        if beginning {
            dragOrigin = previewPanel?.frame.origin ?? RecordingToolbarLayout.visibleToolbar(panel.frame, skin: toolbarSkin).origin
        }
        if let previewPanel {
            previewPanel.setFrameOrigin(CGPoint(x: dragOrigin.x + delta.x, y: dragOrigin.y - delta.y))
            positionPanel()
            return
        }
        toolbarOffset = CGPoint(x: dragOrigin.x + delta.x - region.rect.minX, y: dragOrigin.y - delta.y - region.rect.minY)
        positionPanel()
        let plate = RecordingToolbarLayout.visibleToolbar(panel.frame, skin: toolbarSkin)
        toolbarOffset = CGPoint(x: plate.minX - region.rect.minX, y: plate.minY - region.rect.minY)
    }

    func resetToolbarPosition() {
        toolbarOffset = nil
        if region.geometryIsCurrent { previewPanel?.setFrame(region.rect, display: true) }
        positionPanel()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { closeSafely(); return false }
    func windowDidBecomeKey(_ notification: Notification) {
        syncPinSelection(for: notification.object as? NSWindow)
    }
    func windowDidResignKey(_ notification: Notification) {
        syncPinSelection(for: notification.object as? NSWindow)
    }
    func windowDidMove(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === previewPanel { positionPanel() }
    }

    private func updatePresentation() {
        guard !isClosed else { return }
        shortcuts?.setRecordingActive(canAnnotate)
        if session.state == .finished, let artifact = session.artifact {
            if previewPanel == nil { showPreview(artifact) }
        } else {
            positionPanel(); updateOutline()
        }
    }

    private func showPreview(_ artifact: RecordingArtifact) {
        if let previewPanel {
            previewPanel.orderFrontRegardless()
            let host = previewDialogHost
            (host?.attachedSheet ?? host)?.makeKeyAndOrderFront(nil)
            return
        }
        outline?.close(); outline = nil; outlineView = nil
        closeAnnotationPanels()
        annotationDocument = nil
        let frame = region.geometryIsCurrent ? region.rect : CaptureChromeLayout.clamped(region.rect, in: visibleFrame)
        let preview = RecordingControlPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
        preview.controller = self; preview.delegate = self; preview.title = "录制预览"
        preview.isPreviewSurface = true
        preview.isReleasedWhenClosed = false; preview.hidesOnDeactivate = false; preview.level = .floating
        preview.backgroundColor = .black; preview.hasShadow = pinAppearance.shadowEnabled; preview.isMovableByWindowBackground = true
        preview.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let playback = RecordingPlayback(artifact: artifact)
        let surface = NSHostingView(rootView: RecordingPreviewView(artifact: artifact, playback: playback, controller: self))
        surface.sizingOptions = []
        preview.contentView = surface
        self.playback = playback; previewPanel = preview
        panel?.title = "录制预览工具栏"
        panel?.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel?.contentView = toolbarHost(RecordingPreviewToolbar(controller: self, playback: playback, artifact: artifact))
        positionPanel()
        preview.orderFrontRegardless()
        panel?.makeKeyAndOrderFront(nil)
    }

    private func confirmClosingPreview(_ preview: NSWindow) {
        guard preview.attachedSheet == nil else { return }
        let returnFocus = DialogFocus()
        let wasUnsaved = hasUnsavedArtifact
        PinCloseConfirmation.present(for: preview, kind: wasUnsaved ? .unsavedRecording : .recording) { [weak self] action, suppress in
            guard let self, !isClosed else { return }
            switch action {
            case .cancel: returnFocus.restore()
            case .close:
                returnFocus.restore()
                if suppress {
                    if wasUnsaved { disableDiscardConfirmation() }
                    else { disableCloseConfirmation() }
                }
                closePanels()
            case .save:
                presentArtifactSavePanel(returningFocus: returnFocus) { [weak self] in self?.closePanels() }
            }
        }
    }
    private func cancelPreparationAndClose() {
        operation?.cancel()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await session.cancel(); operation = nil; isWorking = false; closePanels()
        }
    }
    private func screenChanged() {
        if let previewPanel {
            if previewPanel.screen == nil, let screen = NSScreen.main {
                previewPanel.setFrame(CaptureChromeLayout.clamped(previewPanel.frame, in: screen.visibleFrame), display: true)
            }
            positionPanel()
            return
        }
        guard !region.geometryIsCurrent else { positionPanel(); return }
        notice = "显示器或缩放已变化，请重新选择录制范围。"
        outline?.orderOut(nil)
        if countdownRemaining != nil { cancelCountdown() }
        if [.recording, .paused].contains(session.state) { requestStop() }
        else if session.state == .starting { cancelPreparationAndClose() }
        positionPanel()
    }
    private func makeOutline() {
        let outline = MediaCapturePanel(contentRect: region.rect.insetBy(dx: -4, dy: -4), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        outline.isReleasedWhenClosed = false; outline.hidesOnDeactivate = false
        outline.isOpaque = false; outline.backgroundColor = .clear; outline.hasShadow = false
        outline.ignoresMouseEvents = true; outline.level = .floating
        outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = RecordingOutlineView(); outline.contentView = view
        self.outline = outline; outlineView = view
    }

    private func makeControlPanel(title: String, frame: CGRect = .zero) -> RecordingControlPanel {
        let panel = RecordingControlPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.controller = self; panel.delegate = self; panel.title = title
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func makeAnnotationPanels() {
        guard let annotationDocument else { return }
        let panel = makeControlPanel(title: "录制标注画布", frame: region.rect)
        panel.level = .floating
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        let canvas = RecordingAnnotationCanvas(document: annotationDocument)
        canvas.onAnnotations = { [weak self] snapshot in self?.session.setAnnotations(snapshot) }
        canvas.onRenderFailure = { [weak self] error in
            self?.notice = error.localizedDescription
            self?.session.stopForAnnotationFailure(error.localizedDescription)
        }
        panel.contentView = canvas
        annotationPanel = panel; annotationCanvas = canvas
        if !annotationDocument.marks.isEmpty {
            // Show the inherited marks over the live desktop even before
            // countdown. Start rechecks them at the selected output size.
            do {
                let size = try effectiveOptions.contentPixelSize(for: region.pixelSize)
                _ = try canvas.configure(outputSize: size)
            } catch { notice = error.localizedDescription }
        }
        let options = makeControlPanel(title: "录制标注选项")
        options.contentView = toolbarHost(CaptureAnnotationOptionsView(document: annotationDocument, skinOverride: toolbarSkin,
            floatingPanel: true, mainToolbarFrame: { [weak self] in self?.panel?.frame }))
        annotationOptionsPanel = options
    }

    private func updateAnnotationPanels() {
        guard let annotationPanel else { return }
        let showInherited = annotationDocument?.marks.isEmpty == false &&
            [.ready, .failed, .starting].contains(session.state)
        let visible = (canAnnotate || showInherited) && region.geometryIsCurrent
        annotationCanvas?.updateInteraction(isRecording: visible && canAnnotate)
        if visible {
            if !annotationPanel.isVisible { annotationPanel.orderFrontRegardless() }
        } else {
            annotationPanel.orderOut(nil)
        }
        positionPanel()
    }

    private func updateOutline() {
        guard !isClosed else { return }
        if region.geometryIsCurrent && ![.finished, .cancelled].contains(session.state) {
            outlineView?.state = session.state; outlineView?.countdown = countdownRemaining; outlineView?.needsDisplay = true
            outline?.orderFrontRegardless()
        } else {
            outline?.orderOut(nil)
        }
        if countdownRemaining != nil { panel?.orderOut(nil) }
        else if panel?.isVisible == false { panel?.orderFrontRegardless() }
        updateAnnotationPanels()
    }
    private func toolbarHost<Content: View>(_ content: Content) -> NSHostingView<Content> {
        let host = RecordingToolbarHost(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        host.onSizeChange = { [weak self] in self?.scheduleToolbarLayout() }
        return host
    }

    private func scheduleToolbarLayout() {
        guard !toolbarLayoutPending, !isClosed else { return }
        toolbarLayoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            toolbarLayoutPending = false
            positionPanel()
        }
    }

    private func positionPanel() {
        guard let panel, let mainHost = panel.contentView, !isPinned, !isClosed else { return }
        let anchor = previewPanel?.frame ?? region.rect
        mainHost.layoutSubtreeIfNeeded()
        let mainSize = mainHost.fittingSize
        guard mainSize.width > 0, mainSize.height > 0 else { return }

        var optionsSize: CGSize?
        if canAnnotate, region.geometryIsCurrent, let annotationDocument, annotationDocument.tool != .select,
           let optionsHost = annotationOptionsPanel?.contentView {
            optionsHost.layoutSubtreeIfNeeded()
            let size = optionsHost.fittingSize
            if size.width > 0, size.height > 0 { optionsSize = size }
        }
        let screen = previewPanel?.screen ?? region.screen ?? NSScreen.main
        let frames = RecordingToolbarLayout.frames(anchor: anchor, bounds: screen?.visibleFrame ?? region.screenFrame,
                                                   mainSize: mainSize, optionsSize: optionsSize, toolbarOffset: toolbarOffset,
                                                   skin: toolbarSkin, scale: screen?.backingScaleFactor ?? region.scale)
        if frames.main != panel.frame { panel.setFrame(frames.main, display: true) }
        if let options = annotationOptionsPanel {
            if let frame = frames.options {
                if frame != options.frame { options.setFrame(frame, display: true) }
                if !options.isVisible { options.orderFrontRegardless() }
            } else if options.isVisible {
                options.orderOut(nil)
            }
        }
    }

    private var visibleFrame: CGRect {
        previewPanel?.screen?.visibleFrame ?? region.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? region.screenFrame
    }

    private func closeRecordingWindows() {
        panel?.delegate = nil; panel?.controller = nil
        panel?.close(); outline?.close()
        panel?.contentView = nil
        panel = nil; outline = nil; outlineView = nil
        closeAnnotationPanels()
    }

    private func closeAnnotationPanels() {
        shortcuts?.setRecordingActive(false)
        shortcuts = nil
        for panel in [annotationPanel, annotationOptionsPanel].compactMap({ $0 }) {
            panel.delegate = nil; panel.controller = nil; panel.close(); panel.contentView = nil
        }
        annotationPanel = nil; annotationOptionsPanel = nil; annotationCanvas = nil
    }

    private func closePanels() {
        guard !isClosed else { return }
        isClosed = true; operation?.cancel(); operation = nil
        syncPinSelection(for: previewPanel)
        removeCountdownMonitors()
        closeRecordingWindows()
        previewPanel?.delegate = nil; previewPanel?.controller = nil
        previewPanel?.close(); previewPanel?.contentView = nil; previewPanel = nil
        playback?.close(); playback = nil
        if !keepTemporaryExport { try? session.artifact?.removeTemporaryFiles() }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
        onClose?()
    }

    nonisolated private static func export(_ source: URL, to destination: URL) throws {
        if source.standardizedFileURL == destination.standardizedFileURL { return }
        let manager = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".inktray-export-\(UUID().uuidString).\(destination.pathExtension)")
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        // NSSavePanel obtains replacement confirmation; no existing target is
        // removed before the new file has been completely copied.
        if manager.fileExists(atPath: destination.path) { _ = try manager.replaceItemAt(destination, withItemAt: staging) }
        else { try manager.moveItem(at: staging, to: destination) }
    }
}

/// SwiftUI may resolve a different intrinsic size after a state change or the
/// first layout in a window. Re-anchor the window when that measurement arrives.
@MainActor private final class RecordingToolbarHost<Content: View>: NSHostingView<Content> {
    var onSizeChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // WindowServer can pass clicks through SwiftUI's glass layers to the
        // recorded app. Give only the visible plate a nonzero backing alpha.
        if (window as? RecordingControlPanel)?.controller?.toolbarSkin == .glass {
            let plate = RecordingToolbarLayout.visibleToolbar(bounds, skin: .glass)
            let radius = min(plate.height, CaptureChromeLayout.glassTrackHeight) / 2
            NSColor.black.withAlphaComponent(1.0 / 255).setFill()
            NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }
}

@MainActor final class RecordingControlPanel: MediaCapturePanel {
    weak var controller: RecordingController?
    var isPreviewSurface = false
    private var pinnedPress: (point: CGPoint, windowOrigin: CGPoint, didDrag: Bool)?
    private var pinnedZoom = PinnedWindowZoom()

    override func cancelOperation(_ sender: Any?) { controller?.handleEscape() }
    override func sendEvent(_ event: NSEvent) {
        guard isPreviewSurface, let controller, let contentView, attachedSheet == nil else {
            pinnedPress = nil
            super.sendEvent(event)
            return
        }
        if !controller.isPinned {
            if event.type == .leftMouseDown {
                makeKeyAndOrderFront(nil)
                performDrag(with: event)
            } else { super.sendEvent(event) }
            return
        }
        if event.type == .keyDown, event.keyCode == 53 {
            if isKeyWindow, !event.isARepeat { controller.handleEscape() }
            return
        }
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            pinnedPress = nil
            makeKeyAndOrderFront(nil)
            NSMenu.popUpContextMenu(controller.makePinnedMenu(), with: event, for: contentView)
            return
        }
        switch event.type {
        case .leftMouseDown:
            makeKeyAndOrderFront(nil)
            pinnedPress = (screenLocation(of: event), frame.origin, false)
        case .leftMouseDragged, .leftMouseUp:
            guard let press = pinnedPress else { return }
            let released = event.type == .leftMouseUp
            if released { pinnedPress = nil }
            let point = screenLocation(of: event)
            let delta = CGPoint(x: point.x - press.point.x, y: point.y - press.point.y)
            if press.didDrag || hypot(delta.x, delta.y) >= 3 {
                pinnedPress?.didDrag = true
                setFrameOrigin(CGPoint(x: press.windowOrigin.x + delta.x, y: press.windowOrigin.y + delta.y))
            } else if released && frame.contains(point) {
                controller.togglePreviewPlayback()
            }
        case .scrollWheel where isKeyWindow:
            let point = screenLocation(of: event)
            guard PinnedWindowZoom.isVerticalScroll(event), pinnedPress == nil, frame.contains(point) else { return }
            pinnedZoom.scroll(self, originalSize: controller.region.rect.size, deltaY: event.scrollingDeltaY,
                              precise: event.hasPreciseScrollingDeltas, directionInverted: event.isDirectionInvertedFromDevice,
                              anchor: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY))
        default:
            super.sendEvent(event)
        }
    }

    private func screenLocation(of event: NSEvent) -> CGPoint {
        // Window-relative coordinates can lag behind while the same window moves.
        guard let point = event.cgEvent?.location, let primary = NSScreen.screens.first else { return NSEvent.mouseLocation }
        return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let controller, controller.canAnnotate, !(firstResponder is NSTextView),
           event.modifierFlags.intersection([.command, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "z", let document = controller.annotationDocument {
            if event.modifierFlags.contains(.shift) { document.redo() }
            else { document.undo() }
            return true
        }
        if attachedSheet == nil, let controller, controller.ownsPreview(self) {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "s": controller.saveArtifact(); return true
                case "c": controller.copyArtifact(); return true
                case "w": controller.closeSafely(); return true
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.handleEscape() }
        else if isPreviewSurface, controller?.isPinned == true, event.keyCode == 49 { controller?.togglePreviewPlayback() }
        else { super.keyDown(with: event) }
    }
}

@MainActor private final class RecordingOutlineView: NSView {
    var state = RecordingState.ready
    var countdown: Int?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = state == .recording ? .systemRed : state == .paused ? .systemOrange : .controlAccentColor
        color.withAlphaComponent(0.88).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 3, yRadius: 3)
        path.lineWidth = 2; path.stroke()
        if let countdown {
            let text = "\(countdown)" as NSString
            let side = max(1, min(84, bounds.width - 4, bounds.height - 4))
            let corner = side * (16.0 / 84)
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: side * (52.0 / 84), weight: .semibold), .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attributes)
            let badge = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            NSColor.black.withAlphaComponent(0.62).setFill(); NSBezierPath(roundedRect: badge, xRadius: corner, yRadius: corner).fill()
            text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }
    }
}
