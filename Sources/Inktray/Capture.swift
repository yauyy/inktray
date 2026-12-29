import AppKit
import ScreenCaptureKit
import InktrayCore
import SwiftUI
import Combine

enum CaptureAction { case edit, copy, ocr, translate, save, pin, scrollCapture, recording }

@MainActor enum ScreenCaptureService {
    nonisolated static func preserveWindowFraming(_ configuration: SCStreamConfiguration) {
        // ScreenshotManager's display path can still apply the single-window
        // framing defaults. Leaving those true removes borders and shadows.
        configuration.ignoreShadowsDisplay = false
        configuration.ignoreShadowsSingleWindow = false
        configuration.ignoreGlobalClipDisplay = false
        configuration.ignoreGlobalClipSingleWindow = false
    }
    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID { (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    static func captureWindowID(for number: Int) -> CGWindowID? {
        // AppKit also lists pseudo-windows (for example NSStatusBarWindow with
        // 0x1_0000_0000). These are not 32-bit WindowServer IDs.
        guard let id = CGWindowID(exactly: number), id != kCGNullWindowID else { return nil }
        return id
    }
    static func excludedCaptureWindowIDs(in windows: [NSWindow]) -> Set<CGWindowID> {
        Set(windows.compactMap { window in
            guard window is CaptureWindow || (window as? RecordingControlPanel)?.isPreviewSurface == false else { return nil }
            return captureWindowID(for: window.windowNumber)
        })
    }
    static func capture(_ screen: NSScreen, showsCursor: Bool = false) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return try await request(for: screen, showsCursor: showsCursor)(content)
    }
    // Read AppKit state on the main actor. The resulting capture can run
    // while the input panels are being ordered and drawn.
    static func request(for screen: NSScreen, showsCursor: Bool) -> @Sendable (SCShareableContent) async throws -> CGImage {
        let id = screenID(screen)
        let width = Int(screen.frame.width * screen.backingScaleFactor)
        let height = Int(screen.frame.height * screen.backingScaleFactor)
        let windows = NSApp.windows
        let excludedIDs = excludedCaptureWindowIDs(in: windows)
        let retainedIDs = Set(windows.compactMap { captureWindowID(for: $0.windowNumber) }).subtracting(excludedIDs)
        return { content in
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CoreError.message("显示器已断开，请重新选择。") }
            let filter: SCContentFilter
            if !excludedIDs.isEmpty,
               let application = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
                // An overlay can appear or disappear between the window list and
                // the captured frame. Keep the app's ordinary windows and pins by ID.
                let retainedWindows = content.windows.filter { retainedIDs.contains($0.windowID) }
                filter = SCContentFilter(display: display, excludingApplications: [application], exceptingWindows: retainedWindows)
            } else {
                filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excludedIDs.contains($0.windowID) })
            }
            let config = SCStreamConfiguration()
            preserveWindowFraming(config)
            config.width = width
            config.height = height
            config.showsCursor = showsCursor
            config.captureDynamicRange = .SDR
            config.colorSpaceName = CGColorSpace.sRGB
            try Task.checkCancellation()
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }
}

/// One on-screen window, in WindowServer global points (top-left origin).
struct CaptureWindowInfo: Sendable { let bounds: CGRect; let owner: String }

enum CaptureWindowList {
    /// Normal application windows front to back, plus InkTray's visible windows
    /// and pins. Only geometry and the owner name are read; window titles are
    /// never requested, and capture overlays are never offered for selection.
    static func onScreen(ownPID: pid_t, keeping ownWindows: Set<CGWindowID>) -> [CaptureWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  bounds.width >= 8, bounds.height >= 8,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0 else { return nil }
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if pid == ownPID { guard ownWindows.contains(number) else { return nil } }
            else if layer != 0 { return nil }
            return CaptureWindowInfo(bounds: bounds, owner: info[kCGWindowOwnerName as String] as? String ?? "")
        }
    }
    @MainActor static func current() async -> [CaptureWindowInfo] {
        let ownWindows = Set(NSApp.windows.filter {
            let preview = ($0 as? RecordingControlPanel)?.isPreviewSurface == true
            return $0.isVisible && !$0.isMiniaturized && ($0 is PinnedImagePanel || preview || $0.styleMask.contains(.titled)) && !($0 is CaptureWindow)
        }.compactMap { ScreenCaptureService.captureWindowID(for: $0.windowNumber) })
        let pid = ProcessInfo.processInfo.processIdentifier
        return await Task.detached(priority: .userInitiated) { onScreen(ownPID: pid, keeping: ownWindows) }.value
    }
}

private protocol SkinnableCaptureChrome: View {
    var skinOverride: CaptureSkin? { get set }
}

extension CaptureToolbarView: SkinnableCaptureChrome {}
extension CaptureAnnotationOptionsView: SkinnableCaptureChrome {}
extension CaptureSideToolbar: SkinnableCaptureChrome {}
extension CaptureRadiusOptionsView: SkinnableCaptureChrome {}

private extension NSHostingView where Content: SkinnableCaptureChrome {
    func updateToolbarSkin(_ skin: CaptureSkin) {
        var root = rootView
        root.skinOverride = skin
        rootView = root
    }
}

@MainActor final class CaptureCoordinator {
    var onFinish: ((ImageDocument, CaptureAction, CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onCopiedImage: ((CGImage) -> Void)?
    /// Reports the annotation stroke and brush widths whenever the user changes them.
    var onAnnotationDefaultsChange: ((AnnotationDefaults) -> Void)?
    var onCopySampledColor: ((String) -> Bool)?
    var onCopySelectedText: ((String) -> Bool)?
    /// Translates the cropped selection in place without closing capture or opening the translation window.
    var onTranslateInPlace: ((CGImage) async throws -> CaptureTranslationOverlay)?
    var onRetranslate: ((CaptureTranslationOverlay, [Int]) async throws -> CaptureTranslationOverlay)?
    var onCopyTranslation: ((String) -> Bool)?
    var onTranslationDisplayed: ((CaptureTranslationOverlay) -> Void)?
    /// Optional handoff when the user explicitly chooses "Open in Translation Window" from the More menu.
    var onOpenTranslationInWindow: ((ImageDocument, String, String) -> Void)?
    private var settings: UserSettings
    private let primaryAction: CaptureAction
    private let initialDisplayID: CGDirectDisplayID?
    private let capturer: (@MainActor (NSScreen, Bool) async throws -> CGImage)?
    private let windowSource: @MainActor () async -> [CaptureWindowInfo]
    private var windowTask: Task<Void, Never>?
    private var inventory: Task<SCShareableContent?, Never>?
    private var priorityCapture: (id: CGDirectDisplayID, task: Task<CGImage?, Error>)?
    private var preparedWindow: CaptureWindow?
    private var refreshTask: Task<Void, Never>?
    private var translateTask: Task<Void, Never>?
    private var windows: [CaptureWindow] = []
    private var views: [SelectionView] = []
    private var toolbar: NSHostingView<CaptureToolbarView>?
    private var optionsBar: NSHostingView<CaptureAnnotationOptionsView>?
    private var sideToolbar: CaptureSideToolbarHost?
    private var radiusPanel: NSHostingView<CaptureRadiusOptionsView>?
    private var radiusPanelObservation: AnyCancellable?
    private weak var chromeOwner: SelectionView?
    private var manualToolbarOrigin: CGPoint?
    private var dragToolbarOrigin = CGPoint.zero
    private var selectedView: SelectionView?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var lastEscapeKeyDownTimestamp: TimeInterval?
    private var screenObserver: NSObjectProtocol?
    private var pendingMenu: GlobalShortcuts.MenuTracking?
    private var active = true
    private var pendingMediaCompletion = false
    init(settings: UserSettings = UserSettings(), primaryAction: CaptureAction = .edit, initialDisplayID: CGDirectDisplayID? = nil,
         capturer: (@MainActor (NSScreen, Bool) async throws -> CGImage)? = nil,
         windowSource: @escaping @MainActor () async -> [CaptureWindowInfo] = { await CaptureWindowList.current() }) {
        self.settings = settings; self.primaryAction = primaryAction; self.initialDisplayID = initialDisplayID; self.capturer = capturer
        self.windowSource = windowSource
    }
    /// Reads the window list at the moment the desktop is frozen. Pixels and
    /// window geometry are fetched concurrently; input never waits for either.
    private func loadWindows() {
        guard active, settings.captureWindowDetection else { return }
        windowTask?.cancel()
        windowTask = Task { @MainActor [weak self] in
            guard let source = self?.windowSource else { return }
            let list = await source()
            guard let self, self.active, !Task.isCancelled else { return }
            self.applyWindows(list)
        }
    }
    private func applyWindows(_ list: [CaptureWindowInfo]) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for view in views {
            let detected = list.compactMap { info -> SelectionView.DetectedWindow? in
                let rect = CaptureGeometry.viewRect(ofGlobalWindow: info.bounds, screenFrame: view.screen.frame, primaryHeight: primaryHeight)
                    .intersection(view.bounds)
                guard !rect.isNull, rect.width >= 8, rect.height >= 8 else { return nil }
                return SelectionView.DetectedWindow(rect: rect, owner: info.owner)
            }
            view.setDetectedWindows(detected)
        }
    }
    // Build the next selection's controls while idle, without showing a window,
    // listening for input or reading any pixels from the desktop.
    func preloadToolbar() {
        guard active, windows.isEmpty, preparedWindow == nil, settings.captureMainToolbar || settings.captureSideToolbar,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
              let view = try? blankView(screen) else { return }
        preparedWindow = makeWindow(for: view)
        prepareChrome(for: view)
    }
    private func blankView(_ screen: NSScreen) throws -> SelectionView {
        let width = Int(screen.frame.width * screen.backingScaleFactor)
        let height = Int(screen.frame.height * screen.backingScaleFactor)
        if let view = preparedWindow?.contentView as? SelectionView, view.screen === screen, preparedWindow?.frame == screen.frame,
           view.image.width == width, view.image.height == height { return view }
        guard let image = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        else { throw CoreError.message("无法创建截图画布。") }
        return SelectionView(image: image, screen: screen, settings: settings, isImageReady: false)
    }
    /// Outside menu tracking, install the input surface synchronously so an
    /// early drag still belongs to this capture while pixels are loading.
    func prepare(preserving menu: GlobalShortcuts.MenuTracking? = nil, prefetch: Bool = false) throws {
        guard active, windows.isEmpty else { return }
        if let menu {
            preparedWindow = nil
            pendingMenu = menu
            menu.cancelPendingCapture = { [weak self] in self?.cancel() }
            return
        }
        install(try NSScreen.screens.map(blankView), prefetch: prefetch)
    }
    private func stopWaitingForMenu() {
        pendingMenu?.cancelPendingCapture = nil
        pendingMenu = nil
    }
    // Ordering the input panels first can dismiss the menu. Freeze it before
    // handing mouse and keyboard tracking back to the selection views.
    private func start(preserving menu: NSMenu) async throws {
        let screens = NSScreen.screens
        let layout = Self.displayLayout(screens)
        var snapshots: [(NSScreen, CGImage)] = []
        try await captureDisplays(screens) { index, image in
            snapshots.append((screens[index], image))
        }
        guard active, !Task.isCancelled else { return }
        guard !snapshots.isEmpty, Self.displayLayout() == layout else { throw CoreError.message("显示器已变化，请重新截图。") }
        stopWaitingForMenu()
        menu.cancelTrackingWithoutAnimation()
        install(snapshots.map { SelectionView(image: $0.1, screen: $0.0, settings: settings) })
    }
    func start() async throws {
        if let pendingMenu { return try await start(preserving: pendingMenu.menu) }
        try prepare()
        // Populate each existing view in place, preserving any early drag.
        // Give the selected display or the one under the pointer the first request.
        let mouse = NSEvent.mouseLocation
        let selected = selectedView
        let pending = views.filter { !$0.isImageReady }
            .map { view in (view, view === selected ? 0 : view.screen.frame.contains(mouse) ? 1 : 2) }
            .sorted { $0.1 < $1.1 }.map(\.0)
        guard let first = pending.first else { return }
        try await captureDisplays(pending.map(\.screen)) { index, image in
            let view = pending[index]
            guard !view.isImageReady else { return }
            guard view.replaceInitialBackground(image) else { throw CoreError.message("显示器尺寸已变化，请重新截图。") }
            if view === first, chromeOwner !== first {
                DispatchQueue.main.async { [weak self, weak first] in
                    guard let self, let first, self.active, self.selectedView == nil else { return }
                    self.prepareChrome(for: first)
                }
            }
        }
    }
    private func captureDisplays(_ screens: [NSScreen], receive: (Int, CGImage) throws -> Void) async throws {
        // A frozen capture shares the WindowServer inventory, but a refresh
        // must fetch a new one. Custom capture sources never touch the desktop.
        let captureDisplay: @MainActor (NSScreen, Bool) async throws -> CGImage
        if let capturer { captureDisplay = capturer }
        else {
            let content: SCShareableContent
            let early = await inventory?.value
            inventory = nil
            guard active, !Task.isCancelled else { return }
            if let early { content = early }
            else { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
            let priority = early == nil ? nil : priorityCapture
            captureDisplay = { screen, cursor in
                if let priority, priority.id == ScreenCaptureService.screenID(screen) {
                    guard let image = try await priority.task.value else { throw CancellationError() }
                    return image
                }
                return try await ScreenCaptureService.request(for: screen, showsCursor: cursor)(content)
            }
        }
        guard active, !Task.isCancelled else { return }
        defer { priorityCapture = nil }
        let showsCursor = settings.captureCursor
        // ScreenCaptureKit can freeze the displays concurrently. Deliver each
        // result to its original view as soon as it's ready, in any order.
        try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, screen) in screens.enumerated() {
                group.addTask { @MainActor in
                    guard self.active, !Task.isCancelled else { throw CancellationError() }
                    return (index, try await captureDisplay(screen, showsCursor))
                }
            }
            for try await (index, image) in group {
                guard active, !Task.isCancelled else { group.cancelAll(); return }
                try receive(index, image)
            }
        }
    }
    // Controlled local fixture entry for automated interaction checks; never substitutes for a real screen capture.
    func startFixture(_ image: CGImage) { if let screen = NSScreen.main { install([SelectionView(image: image, screen: screen, settings: settings)]) } }
    private func makeWindow(for view: SelectionView) -> CaptureWindow {
        let screen = view.screen, imageReady = view.isImageReady
        let window = CaptureWindow(contentRect:screen.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.level = .screenSaver; window.isOpaque = imageReady
        window.backgroundColor = imageReady ? .black : CaptureWindow.waitingForSnapshotFill
        window.hidesOnDeactivate = false; window.becomesKeyOnlyIfNeeded = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        window.contentView = view; window.initialFirstResponder = view
        return window
    }
    private func prefetchCapture(on screen: NSScreen, displays: [CGDirectDisplayID]) {
        // The first panel already has a WindowServer ID. Only use the early
        // inventory if we can exclude the whole app except for retained windows.
        let lookup = Task.detached(priority: .userInitiated) { () -> SCShareableContent? in
            guard !Task.isCancelled, let content = try? await SCShareableContent.currentProcess,
                  content.applications.contains(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }),
                  displays.allSatisfy({ id in content.displays.contains { $0.displayID == id } }) else { return nil }
            return content
        }
        inventory = lookup
        let request = ScreenCaptureService.request(for: screen, showsCursor: settings.captureCursor)
        priorityCapture = (ScreenCaptureService.screenID(screen), Task.detached(priority: .userInitiated) {
            guard let content = await lookup.value, !Task.isCancelled else { return nil }
            return try await request(content)
        })
    }
    private func install(_ surfaces: [SelectionView], prefetch: Bool = false) {
        guard active, windows.isEmpty else { return }
        for view in surfaces {
            let window = (view.window as? CaptureWindow) ?? makeWindow(for: view)
            view.onChange = { [weak self,weak view] in if let view { self?.selectionChanged(view) } }
            view.onEscape = { [weak self, weak window] in self?.handleEscape(in: window) ?? false }
            view.onSelectionInvalidated = { [weak self, weak view] in
                guard let self, self.selectedView === view else { return }
                self.cancelTranslation()
            }
            view.onRetranslateParagraph = { [weak self, weak view] index in
                guard let self, let view, let overlay = view.translationOverlay else { return }
                self.retranslate(in: view, overlay: overlay, indices: [index])
            }
            view.onCopyParagraph = { [weak self] in self?.onCopyTranslation?($0) ?? false }
            view.onCopySelectedText = { [weak self] text in
                if let copy = self?.onCopySelectedText { return copy(text) }
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString(text, forType: .string)
            }
            view.privacyReview.onResolved = { [weak self, weak view] in
                guard let self, let view, self.selectedView === view else { return }
                if self.pendingMediaCompletion { self.complete(self.primaryAction); return }
                if self.primaryAction != .scrollCapture && self.primaryAction != .recording {
                    view.prepareTextSelection()
                }
            }
            view.onComplete = { [weak self] in self?.complete(self?.primaryAction == .edit ? .copy : self?.primaryAction ?? .copy) }
            view.onCopySampledColor = { [weak self] in self?.onCopySampledColor?($0) ?? false }
            if primaryAction == .scrollCapture || primaryAction == .recording {
                view.onSelectionCommitted = { [weak self, weak view] in
                    guard let self, let view, view.selection.width >= 1, view.selection.height >= 1 else { return }
                    self.pendingMediaCompletion = true
                    self.complete(self.primaryAction)
                }
            }
            view.document.onAnnotationDefaultsChange = { [weak self, weak view] in
                guard let self, let document = view?.document else { return }
                self.onAnnotationDefaultsChange?(document.annotationDefaults)
            }
            windows.append(window); views.append(view)
            if prefetch, capturer == nil, windows.count == 1 {
                let target = surfaces.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? view
                prefetchCapture(on: target.screen, displays: surfaces.map { ScreenCaptureService.screenID($0.screen) })
            }
            window.orderFrontRegardless()
        }
        preparedWindow = nil
        focus()
        loadWindows()
        if let initialDisplayID, let view = views.first(where: { ScreenCaptureService.screenID($0.screen) == initialDisplayID }) { view.selection = view.bounds; view.needsDisplay = true; selectionChanged(view) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.active, !self.windows.contains(where: { window in
                    window.childWindows?.contains { $0 is CaptureGlassPopoverPanel && $0.isVisible } == true
                }) else { return }
                if event.keyCode == 53 { _ = self.handleEscapeKeyDown(event, in: NSApp.keyWindow) }
                else if event.keyCode == 36 { self.complete(self.primaryAction == .edit ? .copy : self.primaryAction) }
            }
        }
        // Menu tracking can restore the previous key window after the action returns.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.active, !self.windows.contains(where: \.isKeyWindow) else { return }
                self.focus()
            }
        }
        // The notification also fires for menu bar, Dock and other work-area
        // changes. Only a real change of displays, frames or scale invalidates
        // the frozen pixels and the overlay geometry.
        let layout = Self.displayLayout()
        screenObserver = NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in if Self.displayLayout() != layout { self?.cancel() } }
        }
    }
    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard active, event.type == .keyDown else { return event }
        let source = event.window ?? NSApp.keyWindow
        if source is CaptureGlassPopoverPanel { return event }
        if event.keyCode == 53 {
            return handleEscapeKeyDown(event, in: source) ? nil : event
        }
        // The in-place editor owns IME composition, multiline Return and undo.
        if source?.firstResponder is NSTextView {
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "s" { complete(.save); return nil }
            return event
        }
        if event.keyCode == 36 {
            if event.modifierFlags.contains(.command), let review = selectedView?.privacyReview, review.isPending {
                review.confirm()
                return nil
            }
            if settings.captureToolbarSkin == .glass, let focus = source?.firstResponder as? NSView {
                let controls: [NSView?] = [toolbar, optionsBar, sideToolbar, radiusPanel]
                if controls.compactMap({ $0 }).contains(where: { focus === $0 || focus.isDescendant(of: $0) }) {
                    return event
                }
            }
            complete(primaryAction == .edit ? .copy : primaryAction)
            return nil
        }
        if let view = selectedView, source?.firstResponder === view, !view.presentation.isRadiusPopoverPresented,
           view.editingSelection.handle(event, transform: view.assetToView, bounds: view.selection) { return nil }
        if let offset = Self.nudgeOffset(keyCode: event.keyCode, modifiers: event.modifierFlags),
           let view = selectedView, source?.firstResponder === view,
           view.presentation.isRadiusPopoverPresented == false, view.nudgeSelection(by: offset) { return nil }
        let commandOnly = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
        if commandOnly, event.charactersIgnoringModifiers?.lowercased() == "a",
           let view = selectedView, !view.presentation.isRadiusPopoverPresented, view.selectAllRecognizedText() { return nil }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" { if event.modifierFlags.contains(.shift) { selectedView?.document.redo() } else { selectedView?.document.undo() }; return nil }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
            if commandOnly, let view = selectedView, view.hasTextSelection { view.copySelectedText(); return nil }
            complete(.copy); return nil
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "s" { complete(.save); return nil }
        return event
    }

    private func handleEscapeKeyDown(_ event: NSEvent, in source: NSWindow?) -> Bool {
        if event.isARepeat || lastEscapeKeyDownTimestamp == event.timestamp { return true }
        guard handleEscape(in: source) else { return false }
        lastEscapeKeyDownTimestamp = event.timestamp
        return true
    }

    private func handleEscape(in source: NSWindow?) -> Bool {
        guard active else { return false }
        if let view = selectedView, view.presentation.isRadiusPopoverPresented {
            view.presentation.isRadiusPopoverPresented = false
            view.focusForKeyboard()
            return true
        }
        if let source, windows.contains(where: { $0 === source }),
           let view = source.contentView as? SelectionView, view.hasFocusedAnnotationEditor { return false }
        if let view = selectedView, view.hasTextSelection || view.textSelection.isDragging {
            view.clearTextSelection()
            view.feedback = ""
            view.needsDisplay = true
            return true
        }
        cancel()
        return true
    }
    /// Arrow keys move the selection by one point; Shift moves ten. Other
    /// modifier combinations stay with the system and focused controls.
    static func nudgeOffset(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> CGPoint? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        guard flags.isEmpty || flags == .shift else { return nil }
        let step: CGFloat = flags == .shift ? 10 : 1
        switch keyCode {
        case 123: return CGPoint(x: -step, y: 0)
        case 124: return CGPoint(x: step, y: 0)
        case 125: return CGPoint(x: 0, y: step) // The capture view is flipped.
        case 126: return CGPoint(x: 0, y: -step)
        default: return nil
        }
    }
    func focus() {
        guard active else { return }
        let view = selectedView ?? views.first(where: { $0.screen.frame.contains(NSEvent.mouseLocation) }) ?? views.first
        // Never call NSApp.activate here: activating the application raises any
        // open translation/settings/editor window above the user's target app.
        view?.focusForKeyboard()
    }
    func cancel() { guard active else { return }; close(); onCancel?() }
    struct DisplayLayout: Equatable { let id: CGDirectDisplayID; let frame: CGRect; let scale: CGFloat }
    static func displayLayout(_ screens: [NSScreen] = NSScreen.screens) -> [DisplayLayout] {
        screens.map { DisplayLayout(id: ScreenCaptureService.screenID($0), frame: $0.frame, scale: $0.backingScaleFactor) }
    }
    private func close() {
        active = false
        preparedWindow = nil
        inventory?.cancel(); inventory = nil
        priorityCapture?.task.cancel(); priorityCapture = nil
        stopWaitingForMenu()
        refreshTask?.cancel(); refreshTask = nil
        cancelTranslation()
        windowTask?.cancel(); windowTask = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }; keyMonitor = nil
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }; globalKeyMonitor = nil
        toolbar?.removeFromSuperview(); toolbar = nil
        optionsBar?.removeFromSuperview(); optionsBar = nil
        sideToolbar?.removeFromSuperview(); sideToolbar = nil
        radiusPanel?.removeFromSuperview(); radiusPanel = nil; radiusPanelObservation = nil
        chromeOwner = nil
        views.forEach { $0.privacyReview.reset(); $0.invalidateTextSelection() }
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }; windows.removeAll(); views.removeAll(); selectedView = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }; screenObserver = nil
    }
    private func complete(_ action: CaptureAction) {
        guard active, selectedView?.hasUncommittedGesture != true else { return }
        if let view = selectedView, view.settings.smartPrivacyEnabled {
            view.commitTextEditing()
            view.privacyReview.prepare(in: view)
            if !view.privacyReview.approved(in: view) {
                if view.privacyReview.scanning && !pendingMediaCompletion {
                    view.privacyReview.afterCleanScan = { [weak self, weak view] in
                        guard let self, let view, self.selectedView === view,
                              !view.hasFocusedAnnotationEditor else { return }
                        self.complete(action)
                    }
                }
                view.feedback = "请先确认遮挡或跳过，再继续操作"
                view.needsDisplay = true
                return
            }
        }
        if action == .translate {
            translateInPlace()
            return
        }
        guard selectedView?.presentation.isRefreshing != true else {
            selectedView?.feedback = "正在刷新截图，请稍候"; selectedView?.needsDisplay = true; return
        }
        selectedView?.commitTextEditing()
        guard active, let view = selectedView, view.isImageReady, let rect = CaptureGeometry.pixelRect(view.selection,viewSize:view.bounds.size,imageSize:view.document.size), rect.width >= 2,rect.height >= 2 else { return }
        let result: ImageDocument
        if action == .scrollCapture || action == .recording {
            // Live capture replaces the initial pixels. Preserve annotations as
            // editable layers in region coordinates, including existing masks.
            guard let base = view.image.cropping(to: rect) else { return }
            result = ImageDocument(image: base)
            let offset = CGPoint(x: -rect.minX, y: -rect.minY)
            let marks = view.document.marks.filter { ImageRenderer.paintedBounds($0).intersects(rect) }
            result.append(contentsOf: marks.map { $0.translated(by: offset) })
        } else {
            guard let flattened = view.croppedImage() else { return }
            result = ImageDocument(image: flattened)
        }
        if action == .copy && !settings.copyClosesCapture {
            guard let image = result.flattened() else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: result.size)]) {
                onCopiedImage?(image)
                view.feedback = "已复制，可继续标注"
            } else { view.feedback = "写入剪贴板失败" }
            view.needsDisplay = true
            return
        }
        // Convert the final pixel crop back to global screen points before disposing the overlay.
        let sx = view.screen.frame.width / view.document.size.width
        let sy = view.screen.frame.height / view.document.size.height
        let frame = CGRect(x: view.screen.frame.minX + rect.minX * sx,
                           y: view.screen.frame.maxY - rect.maxY * sy,
                           width: rect.width * sx, height: rect.height * sy)
        close(); onFinish?(result,action,frame)
    }

    func translateInPlace() {
        guard active, let view = selectedView, view.isImageReady, view.privacyReview.approved(in: view),
              view.selection.width >= 2, view.selection.height >= 2 else { return }
        guard !view.presentation.isRefreshing else {
            view.feedback = "正在刷新截图，请稍候"; view.needsDisplay = true; return
        }
        guard translateTask == nil else { return }
        view.presentation.isRadiusPopoverPresented = false
        if let overlay = view.translationOverlay {
            let pending = overlay.pendingIndices
            if !pending.isEmpty { retranslate(in: view, overlay: overlay, indices: pending); return }
            guard !overlay.blocks.isEmpty else { openTranslationInWindow(); return }
            let visible = view.toggleTranslationOverlayVisibility()
            view.feedback = visible ? "已显示译文 · 再次点击翻译可切换原文" : "已显示原文 · 再次点击翻译可查看译文"
            view.needsDisplay = true
            return
        }
        guard let translator = onTranslateInPlace else {
            view.feedback = "翻译服务未就绪"; view.needsDisplay = true; return
        }
        view.commitTextEditing()
        guard let cropped = view.croppedImage(includeTranslationOverlay: false) else { return }
        runTranslation(in: view, feedback: "正在识别并翻译…") { try await translator(cropped) }
    }

    private func cancelTranslation() {
        translateTask?.cancel()
        translateTask = nil
        selectedView?.presentation.isTranslating = false
    }

    private func retranslate(in view: SelectionView, overlay: CaptureTranslationOverlay, indices: [Int]) {
        guard active, selectedView === view, translateTask == nil, !view.presentation.isRefreshing,
              let onRetranslate, indices.allSatisfy(overlay.blocks.indices.contains) else { return }
        runTranslation(in: view, feedback: indices.count == 1 ? "正在重新翻译此段…" : "继续翻译剩余 \(indices.count) 段…") {
            try await onRetranslate(overlay, indices)
        }
    }

    func showTranslationProgress(_ overlay: CaptureTranslationOverlay) {
        guard active, !Task.isCancelled, let view = selectedView, view.presentation.isTranslating else { return }
        view.applyTranslationOverlay(overlay)
        let count = overlay.blocks.count
        view.feedback = "正在翻译 · \(count - overlay.pendingIndices.count)/\(count) 段"
    }

    private func runTranslation(in view: SelectionView, feedback: String,
                                work: @escaping @MainActor () async throws -> CaptureTranslationOverlay) {
        let capturedSelection = view.selection
        let capturedRevision = view.document.revision
        view.presentation.isTranslating = true
        view.feedback = feedback
        view.needsDisplay = true
        translateTask = Task { @MainActor [weak self, weak view] in
            guard let self, let view, !Task.isCancelled else { return }
            // A cancelled job must never release a newer job's busy state.
            defer { if !Task.isCancelled { view.presentation.isTranslating = false; self.translateTask = nil } }
            do {
                let overlay = try await work()
                guard !Task.isCancelled, self.active, self.selectedView === view,
                      view.selection == capturedSelection, view.document.revision == capturedRevision else { return }
                if overlay.isEmpty {
                    view.feedback = "选区内没有检测到文字"
                } else {
                    view.applyTranslationOverlay(overlay)
                    if view.presentation.hasPendingTranslation {
                        view.feedback = "此段已更新 · 点翻译可继续其余 \(overlay.pendingIndices.count) 段"
                    } else {
                        if overlay.blocks.isEmpty {
                            view.feedback = "未能定位原文字行 · 再次点击翻译可在窗口查看译文"
                        } else if view.document.tool != .select {
                            view.feedback = "已原位翻译 · 切到选择工具可操作单段译文"
                        } else {
                            view.feedback = "悬停看原文 · 单击复制 · 右键重译 · 再点翻译切换原文"
                        }
                        self.onTranslationDisplayed?(overlay)
                    }
                }
                view.needsDisplay = true
            } catch is CancellationError {
                guard !Task.isCancelled, self.active, self.selectedView === view else { return }
                view.feedback = ""; view.needsDisplay = true
            } catch {
                guard !Task.isCancelled, self.active, self.selectedView === view else { return }
                let retry = view.presentation.hasPendingTranslation ? "点翻译继续剩余 \(view.translationOverlay?.pendingIndices.count ?? 0) 段 · " : ""
                view.feedback = "\(retry)翻译失败：\(error.localizedDescription)"
                view.needsDisplay = true
            }
        }
    }

    private func copyTranslationText() {
        guard active, let view = selectedView,
              let text = view.translationOverlay?.translatedText.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        view.feedback = "译文已复制"
        view.needsDisplay = true
    }

    private func openTranslationInWindow() {
        guard active, let view = selectedView, let overlay = view.translationOverlay,
              !view.presentation.hasPendingTranslation,
              let cropped = view.croppedImage(includeTranslationOverlay: false) else { return }
        let doc = ImageDocument(image: cropped)
        let source = overlay.sourceText, translated = overlay.translatedText
        close()
        onOpenTranslationInWindow?(doc, source, translated)
    }
    private func selectionChanged(_ view: SelectionView) {
        guard active, views.contains(where: { $0 === view }) else { return }
        if let previous = selectedView, previous !== view {
            previous.privacyReview.reset(); previous.commitTextEditing(); previous.clearTranslationOverlay()
            previous.invalidateTextSelection()
            previous.setColorPicking(false); previous.selection = .zero; previous.needsDisplay = true
        }
        selectedView = view
        view.privacyReview.prepare(in: view)
        if pendingMediaCompletion, view.isImageReady, !view.isDraggingSelection {
            complete(primaryAction); return
        }
        guard view.isImageReady, view.selection.width >= 2, view.selection.height >= 2 else {
            view.invalidateTextSelection()
            if let chromeOwner { ToolbarHoverTarget.clear(in: chromeOwner) }
            toolbar?.isHidden = true; optionsBar?.isHidden = true; sideToolbar?.isHidden = true; radiusPanel?.isHidden = true
            return
        }
        if primaryAction != .scrollCapture && primaryAction != .recording {
            view.prepareTextSelection()
        }
        prepareChrome(for: view)
        layoutChrome()
    }
    private func prepareChrome(for view: SelectionView) {
        if chromeOwner !== view {
            if let chromeOwner { ToolbarHoverTarget.clear(in: chromeOwner) }
            toolbar?.removeFromSuperview(); optionsBar?.removeFromSuperview(); sideToolbar?.removeFromSuperview(); radiusPanel?.removeFromSuperview()
            toolbar = nil; optionsBar = nil; sideToolbar = nil; radiusPanel = nil; radiusPanelObservation = nil
            chromeOwner = view
            manualToolbarOrigin = nil
            let configuration = settings.captureToolbar.normalized
            if settings.captureMainToolbar {
                let host = NSHostingView(rootView: CaptureToolbarView(document: view.document,
                    onAction: { [weak self] in self?.complete($0) }, onCancel: { [weak self] in self?.cancel() },
                    onDrag: { [weak self] delta, beginning in self?.dragToolbar(delta, beginning: beginning) },
                    onResetPosition: { [weak self] in self?.manualToolbarOrigin = nil; self?.layoutChrome() },
                    onRefresh: { [weak self] in self?.refreshSelection() },
                    onPrivacyCheck: settings.smartPrivacyEnabled ? { [weak self, weak view] in
                        guard let view else { return }
                        self?.cancelTranslation()
                        view.clearTranslationOverlay()
                        view.commitTextEditing()
                        view.privacyReview.prepare(in: view, force: true)
                    } : nil,
                    onRadiusPreset: { [weak view] in view?.presentation.cornerRadius = $0 },
                    onCopyTranslation: { [weak self] in self?.copyTranslationText() },
                    onOpenTranslationWindow: { [weak self] in self?.openTranslationInWindow() },
                    onColorPicker: { [weak self, weak view] in
                        if let view { view.setColorPicking(!view.presentation.isColorPicking) }
                        self?.layoutChrome()
                    },
                    onAnnotationToolSelected: { [weak self, weak view] in
                        view?.setColorPicking(false)
                        self?.layoutChrome()
                    },
                    presentation: view.presentation,
                    configuration: configuration, skinOverride: settings.captureToolbarSkin,
                    glassBackdrop: { [weak self, weak view] in
                        guard let view, let host = self?.toolbar else { return nil }
                        return CaptureGlassBackdrop(image: view.image, canvasSize: view.bounds.size, toolbarOrigin: host.frame.origin)
                    }))
                host.sizingOptions = []; host.identifier = NSUserInterfaceItemIdentifier("capture-toolbar"); view.addSubview(host); toolbar = host
                let options = NSHostingView(rootView: CaptureAnnotationOptionsView(document: view.document, skinOverride: settings.captureToolbarSkin,
                    mainToolbarFrame: { [weak self] in
                        guard let bar = self?.toolbar, let window = bar.window, !bar.isHidden else { return nil }
                        return window.convertToScreen(bar.convert(bar.bounds, to: nil))
                    },
                    glassBackdrop: { [weak self, weak view] in
                        guard let view, let host = self?.optionsBar else { return nil }
                        return CaptureGlassBackdrop(image: view.image, canvasSize: view.bounds.size, toolbarOrigin: host.frame.origin)
                    }))
                options.sizingOptions = [.intrinsicContentSize]; options.identifier = NSUserInterfaceItemIdentifier("capture-options"); view.addSubview(options); optionsBar = options
            }
            if settings.captureSideToolbar && !configuration.visibleSideItems.isEmpty {
                let side = CaptureSideToolbarHost(rootView: CaptureSideToolbar(presentation: view.presentation,
                    onAction: { [weak self] in self?.complete($0) },
                    onRefresh: { [weak self] in self?.refreshSelection() }, configuration: configuration,
                    skinOverride: settings.captureToolbarSkin, glassBackdrop: { [weak self, weak view] in
                        guard let view, let host = self?.sideToolbar else { return nil }
                        return CaptureGlassBackdrop(image: view.image, canvasSize: view.bounds.size, toolbarOrigin: host.frame.origin)
                    }))
                side.sizingOptions = []; side.isHidden = true
                side.identifier = NSUserInterfaceItemIdentifier("capture-side"); view.addSubview(side); sideToolbar = side
                if configuration.visibleSideItems.contains(.radius) {
                    let radius = NSHostingView(rootView:CaptureRadiusOptionsView(presentation:view.presentation, skinOverride: settings.captureToolbarSkin))
                    radius.sizingOptions = []; radius.identifier = NSUserInterfaceItemIdentifier("capture-radius"); view.addSubview(radius); radiusPanel = radius
                    radiusPanelObservation = view.presentation.$isRadiusPopoverPresented.dropFirst().sink { [weak self] _ in
                        DispatchQueue.main.async { [weak self] in self?.layoutChrome() }
                    }
                }
            }
            // Only warm the first visible controls. Hidden hosts cannot intercept
            // input or show up in the screen image while the pixels are pending.
            toolbar?.isHidden = true; optionsBar?.isHidden = true; radiusPanel?.isHidden = true
            if selectedView == nil {
                let frames = CaptureChromeLayout.arrange(selection: .zero, bounds: view.bounds, manualOrigin: nil,
                    showsSide: sideToolbar != nil, showsMain: toolbar != nil, configuration: configuration, skin: settings.captureToolbarSkin)
                toolbar?.frame = frames.toolbar; sideToolbar?.frame = frames.side
                toolbar?.layoutSubtreeIfNeeded(); sideToolbar?.layoutSubtreeIfNeeded()
            }
        }
    }
    private func dragToolbar(_ delta: CGPoint, beginning: Bool) {
        guard let toolbar else { return }
        if beginning { dragToolbarOrigin = toolbar.frame.origin }
        manualToolbarOrigin = CGPoint(x: dragToolbarOrigin.x + delta.x, y: dragToolbarOrigin.y + delta.y)
        layoutChrome()
    }
    private func layoutChrome() {
        guard let view = selectedView, chromeOwner === view, view.isImageReady,
              view.selection.width >= 2, view.selection.height >= 2 else { return }
        let frames = CaptureChromeLayout.arrange(selection:view.selection, bounds:view.bounds, manualOrigin:manualToolbarOrigin,
                                                showsSide: sideToolbar != nil, showsMain: toolbar != nil, configuration: settings.captureToolbar, skin: settings.captureToolbarSkin)
        toolbar?.isHidden = false
        toolbar?.frame = frames.toolbar
        optionsBar?.isHidden = view.presentation.isColorPicking || [.select, .crop].contains(view.document.tool)
        if let optionsBar, !optionsBar.isHidden {
            // The layout reserves the widest tool to keep the main/side bars
            // stable. Only the visible options surface may intercept input;
            // transparent space on either side still belongs to the canvas.
            optionsBar.layoutSubtreeIfNeeded()
            optionsBar.frame = frames.optionsHost(size: optionsBar.fittingSize, skin: settings.captureToolbarSkin)
        }
        sideToolbar?.frame = frames.side
        sideToolbar?.isHidden = false
        if view.isDraggingSelection { ToolbarHoverTarget.clear(in: view) }
        radiusPanel?.isHidden = !view.presentation.isRadiusPopoverPresented
        radiusPanel?.frame = frames.radius
        view.privacyReview.layout()
        view.window?.invalidateCursorRects(for: view)
    }
    func updateToolbarSkin(_ skin: CaptureSkin) {
        guard active, skin != settings.captureToolbarSkin else { return }
        if let chromeOwner { ToolbarHoverTarget.clear(in: chromeOwner) }
        settings.captureToolbarSkin = skin
        for view in views { view.updateToolbarSkin(skin) }
        toolbar?.updateToolbarSkin(skin)
        optionsBar?.updateToolbarSkin(skin)
        sideToolbar?.updateToolbarSkin(skin)
        radiusPanel?.updateToolbarSkin(skin)
        layoutChrome()
    }

    var currentSelectionView: SelectionView? { selectedView }
    func refreshSelection() {
        guard active, refreshTask == nil, let view = selectedView, !view.selection.isEmpty else { return }
        cancelTranslation()
        view.clearTranslationOverlay()
        view.invalidateTextSelection()
        view.commitTextEditing()
        view.updateColorPreview(at: nil)
        view.presentation.isRadiusPopoverPresented = false
        view.presentation.isRefreshing = true; view.feedback = "正在刷新截图…"; view.needsDisplay = true
        refreshTask = Task { @MainActor [weak self, weak view] in
            guard let self, let view else { return }
            defer { view.presentation.isRefreshing = false; self.refreshTask = nil }
            do {
                // ScreenCaptureService excludes the capture overlay and its controls,
                // while keeping every independently pinned image in the composition.
                let latest: CGImage
                if let capturer = self.capturer { latest = try await capturer(view.screen, self.settings.captureCursor) }
                else { latest = try await ScreenCaptureService.capture(view.screen, showsCursor: self.settings.captureCursor) }
                guard !Task.isCancelled, self.active, self.selectedView === view else { return }
                guard view.replaceBackground(latest) else {
                    view.feedback = "显示器尺寸已变化，请重新截图"; view.needsDisplay = true; return
                }
                view.feedback = "已刷新截图"; view.needsDisplay = true
                self.loadWindows()
            } catch {
                guard !Task.isCancelled, self.active, self.selectedView === view else { return }
                view.feedback = "刷新失败，已保留原截图：\(error.localizedDescription)"; view.needsDisplay = true
            }
        }
    }
}

@MainActor final class CaptureWindow: NSPanel {
    // Zero-alpha pixels let the previous app keep WindowServer's cursor until the mouse
    // moves. The lowest nonzero 8-bit alpha makes the waiting panel an input surface.
    // ScreenCaptureService excludes the capture panels when obtaining the original pixels.
    static let waitingForSnapshotFill = NSColor.black.withAlphaComponent(1.0 / 255)
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class SelectionView: NSView {
    var image: CGImage { document.image }
    let screen: NSScreen
    let document: ImageDocument
    private(set) var settings: UserSettings
    private(set) var isImageReady: Bool
    let presentation = CapturePresentation()
    private(set) var translationOverlay: CaptureTranslationOverlay?
    private var cachedTranslationLayout: CaptureTranslationLayout?
    var translationHint: CaptureTranslationHint?
    var onRetranslateParagraph: ((Int) -> Void)?
    var onCopyParagraph: ((String) -> Bool)?
    private var pendingParagraphClick: Int?
    var selection = CGRect.zero
    var feedback = ""
    var onChange: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onSelectionInvalidated: (() -> Void)?
    var onComplete: (() -> Void)?
    var onSelectionCommitted: (() -> Void)?
    var onCopySampledColor: ((String) -> Bool)?
    var onCopySelectedText: ((String) -> Bool)?
    private var start = CGPoint.zero
    private var original = CGRect.zero
    private var resizeAnchor = CGPoint.zero
    private var dragging = -1
    let editingSelection = AnnotationSelection()
    let privacyReview = PrivacyReview()
    let textSelection = CaptureTextSelection()
    private var current: ImageMark?
    private var shapeResize = ShapeAnnotationResize()
    private var penStroke = PenStrokeConstraint()
    private var toolCursor = AnnotationCursor()
    private var cached: CGImage?
    private var cachedRevision = -1
    private var cachedLiveID: UUID?
    // Reused NSImage wrappers keep AppKit's drawing cache across frames.
    private var baseWrapper: NSImage?
    private var cachedWrapper: NSImage?
    private var pointer = CGPoint.zero
    private var colorSampler: CapturePixelSampler?
    private var colorPreview: (value: String, color: NSColor, frame: CGRect)?
    private(set) var isDraggingSelection = false
    struct DetectedWindow { let rect: CGRect; let owner: String }
    /// Windows on this display, front to back, clipped to the view.
    private(set) var detectedWindows: [DetectedWindow] = []
    private var hoveredWindow: Int?
    private var pendingWindowClick: Int?
    /// Movement up to this distance is still a click that selects a window.
    static let windowClickSlop: CGFloat = 4
    private var tracking: NSTrackingArea?
    private var observation: AnyCancellable?
    private var appearanceObservation: AnyCancellable?
    private var updatePending = false
    private lazy var textEditor = AnnotationTextEditor(host: self, document: document)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if onEscape?() != true { super.cancelOperation(sender) }
    }
    var hasUncommittedGesture: Bool {
        isDraggingSelection || current != nil || shapeResize.isResizing || editingSelection.isDragging || textSelection.isDragging
    }

    var isTextSelectionActive: Bool {
        isImageReady && !presentation.isRefreshing && !presentation.isColorPicking &&
        !presentation.isTranslationOverlayVisible && !privacyReview.isPending &&
        document.tool == .select && !textEditor.isEditing && !isDraggingSelection &&
        selection.width >= 2 && selection.height >= 2
    }

    var hasFocusedAnnotationEditor: Bool { textEditor.isEditing && window?.firstResponder is NSTextView }
    func focusForKeyboard() {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
    }
    init(image: CGImage,screen: NSScreen,settings: UserSettings,isImageReady: Bool = true) {
        self.screen = screen; self.settings = settings; self.isImageReady = isImageReady; document = ImageDocument(image:image)
        document.applyAnnotationDefaults(settings.annotationDefaults)
        super.init(frame:CGRect(origin:.zero,size:screen.frame.size))
        document.onMutation = { [weak self] in
            guard let self else { return }
            self.colorSampler = nil
            self.updateColorPreview(at: nil)
            self.clearTranslationOverlay()
            self.invalidateTextSelection()
            self.needsDisplay = true
        }
        textSelection.onLinesUpdated = { [weak self] in
            self?.refreshCursorAfterTextRecognition()
        }
        textEditor.onChange = { [weak self] in self?.cachedRevision = -1; self?.cachedLiveID = nil; self?.needsDisplay = true }
        appearanceObservation = presentation.$cornerRadius.dropFirst().sink { [weak self] _ in
            self?.commitTextEditing(); self?.needsDisplay = true
        }
        observation = document.objectWillChange.sink { [weak self] in
            guard let self, !self.updatePending else { return }
            self.updatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updatePending = false
                self.editingSelection.validate()
                if self.document.tool != .text { self.commitTextEditing() }
                if self.document.tool != .select { self.hideTranslationHint(); self.textSelection.clearSelection() }
                self.window?.invalidateCursorRects(for: self); self.needsDisplay = true
                if !self.selection.isEmpty { self.onChange?() }
            }
        }
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() { if let tracking { removeTrackingArea(tracking) }; let area = NSTrackingArea(rect:bounds,options:[.mouseMoved,.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self); addTrackingArea(area); tracking = area; super.updateTrackingAreas() }
    func commitTextEditing() { textEditor.commit() }
    func cancelTextEditing() { textEditor.cancel() }
    func applyTranslationOverlay(_ overlay: CaptureTranslationOverlay) {
        hideTranslationHint()
        textSelection.clearSelection()
        translationOverlay = overlay
        cachedTranslationLayout = nil
        presentation.hasPendingTranslation = !overlay.pendingIndices.isEmpty
        presentation.hasTranslationOverlay = !overlay.isEmpty && !presentation.hasPendingTranslation
        presentation.canShowTranslationInPlace = !overlay.blocks.isEmpty
        presentation.isTranslationOverlayVisible = presentation.canShowTranslationInPlace
        needsDisplay = true
    }
    @discardableResult func toggleTranslationOverlayVisibility() -> Bool {
        guard presentation.canShowTranslationInPlace else { return false }
        hideTranslationHint()
        presentation.isTranslationOverlayVisible.toggle()
        if presentation.isTranslationOverlayVisible { textSelection.clearSelection() }
        else { prepareTextSelection() }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        return presentation.isTranslationOverlayVisible
    }
    func clearTranslationOverlay() {
        guard translationOverlay != nil || presentation.isTranslating || presentation.hasTranslationOverlay else { return }
        hideTranslationHint()
        pendingParagraphClick = nil
        translationOverlay = nil
        cachedTranslationLayout = nil
        presentation.hasPendingTranslation = false
        presentation.hasTranslationOverlay = false
        presentation.canShowTranslationInPlace = false
        presentation.isTranslationOverlayVisible = false
        onSelectionInvalidated?()
    }
    @discardableResult func replaceInitialBackground(_ image: CGImage) -> Bool {
        guard !isImageReady, replaceBackground(image) else { return false }
        isImageReady = true
        window?.backgroundColor = .black; window?.isOpaque = true
        if let window {
            window.invalidateCursorRects(for: self)
            let pointer = NSEvent.mouseLocation
            if NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber {
                canvasCursor(at: convert(window.convertPoint(fromScreen: pointer), from: nil))?.set()
            }
        }
        needsDisplay = true
        // Loading an idle monitor must not take ownership from the monitor
        // where the user has already started a selection.
        if !selection.isEmpty { onChange?() }
        return true
    }
    @discardableResult func replaceBackground(_ image: CGImage) -> Bool {
        guard document.refreshBackground(image) else { return false }
        privacyReview.reset()
        privacyReview.prepare(in: self)
        cached = nil; cachedRevision = -1; cachedLiveID = nil; baseWrapper = nil; cachedWrapper = nil; needsDisplay = true; return true
    }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); baseWrapper = nil; cachedWrapper = nil; cachedRevision = -1; cachedLiveID = nil }
    func setDetectedWindows(_ list: [DetectedWindow]) {
        detectedWindows = list; hoveredWindow = nil; pendingWindowClick = nil
        let location = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        setHoveredWindow(location.flatMap(windowIndex(at:)))
    }
    /// The window that a click would select now, if any.
    var highlightedWindow: DetectedWindow? {
        guard selection.isEmpty, let hoveredWindow, hoveredWindow < detectedWindows.count else { return nil }
        return detectedWindows[hoveredWindow]
    }
    private func windowIndex(at point: CGPoint) -> Int? {
        guard selection.isEmpty, bounds.contains(point) else { return nil }
        return CaptureGeometry.frontmostIndex(at: point, in: detectedWindows.map(\.rect))
    }
    private func setHoveredWindow(_ index: Int?) {
        guard index != hoveredWindow else { return }
        hoveredWindow = index; needsDisplay = true
    }
    private func drawWindowHighlight(_ highlighted: DetectedWindow) {
        let border = NSBezierPath(rect: highlighted.rect.insetBy(dx: 1, dy: 1)); border.lineWidth = 2
        if settings.captureToolbarSkin == .system {
            NSColor.controlAccentColor.setStroke(); border.stroke()
        } else {
            strokeSelection(border)
        }
        guard settings.captureInfo, let pixels = CaptureGeometry.pixelRect(highlighted.rect, viewSize: bounds.size, imageSize: document.size) else { return }
        let size = "\(Int(pixels.width)) × \(Int(pixels.height)) px"
        drawLabel(highlighted.owner.isEmpty ? size : "\(highlighted.owner) · \(size)", at: CGPoint(x: highlighted.rect.minX, y: max(8, highlighted.rect.minY - 29)))
    }
    /// Selection keyboard nudge, in view points, kept inside the display.
    @discardableResult func nudgeSelection(by offset: CGPoint) -> Bool {
        guard !selection.isEmpty, current == nil, !isDraggingSelection, !shapeResize.isResizing else { return false }
        let origin = CGPoint(x: min(bounds.width - selection.width, max(0, selection.minX + offset.x)),
                             y: min(bounds.height - selection.height, max(0, selection.minY + offset.y)))
        // At a display edge the key is still consumed: it belongs to the selection.
        guard origin != selection.origin else { return true }
        clearTranslationOverlay()
        invalidateTextSelection()
        selection.origin = origin; needsDisplay = true; onChange?(); return true
    }
    /// Renders only the mark in progress, over the already composed marks,
    /// inside the mark's own painted extent. The pixels match the committed
    /// render because obscure styles sample the same composed area.
    func inProgressPreview(_ mark: ImageMark, over composed: CGImage? = nil) -> (image: CGImage, rect: CGRect)? {
        guard let first = mark.points.first else { return nil }
        let base = composed ?? cached ?? image
        var extent = mark.points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        if mark.tool == .number { extent = extent.union(ImageRenderer.numberBounds(mark)) }
        // Arrow heads reach max(18, width × 4) beyond the end point.
        let reach = max(18, mark.width * 4) + 4
        let region = extent.insetBy(dx: -reach, dy: -reach).integral.intersection(CGRect(origin: .zero, size: document.size))
        guard !region.isNull, !region.isEmpty, let piece = base.cropping(to: region) else { return nil }
        var local = mark
        local.points = mark.points.map { CGPoint(x: $0.x - region.minX, y: $0.y - region.minY) }
        guard let rendered = ImageRenderer.render(image: piece, marks: [local]) else { return nil }
        let sx = bounds.width / document.size.width, sy = bounds.height / document.size.height
        return (rendered, CGRect(x: region.minX * sx, y: region.minY * sy, width: region.width * sx, height: region.height * sy))
    }
    var selectedPixelRect: CGRect? {
        CaptureGeometry.pixelRect(selection, viewSize: bounds.size, imageSize: document.size)
    }

    // Layout uses the logical size of the actual OCR crop, including its fractional edge pixels.
    private func translationLayout(for overlay: CaptureTranslationOverlay, size: CGSize) -> CaptureTranslationLayout {
        if let cachedTranslationLayout, cachedTranslationLayout.size == size { return cachedTranslationLayout }
        let layout = overlay.layout(for: size)
        cachedTranslationLayout = layout
        return layout
    }

    func translationHit(at point: CGPoint) -> (index: Int, frame: CGRect)? {
        guard presentation.isTranslationOverlayVisible, let overlay = translationOverlay,
              document.tool == .select, !editingSelection.isSelected, !textEditor.isEditing,
              !privacyReview.isPending, !presentation.isColorPicking, !presentation.isRadiusPopoverPresented, !isDraggingSelection,
              selectionPath.contains(point), !isOverCaptureChrome(point), resizeHandle(at: point) == nil,
              let rect = selectedPixelRect?.applying(assetToView) else { return nil }
        let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
        guard let hit = translationLayout(for: overlay, size: rect.size).paragraph(at: local) else { return nil }
        return (hit.index, hit.frame.offsetBy(dx: rect.minX, dy: rect.minY))
    }

    func croppedImage(includeTranslationOverlay: Bool = true) -> CGImage? {
        guard isImageReady, let rect = selectedPixelRect,
              let rawCrop = document.flattened(in: rect) else { return nil }
        let pointScale = document.size.width / bounds.width
        var crop = rawCrop
        if includeTranslationOverlay, presentation.isTranslationOverlayVisible, let overlay = translationOverlay {
            let layout = translationLayout(for: overlay, size: rect.applying(assetToView).size)
            crop = overlay.composited(onto: rawCrop, pointScale: pointScale, layout: layout) ?? rawCrop
        }
        return CaptureImageOutput.rounded(crop, radius: effectiveCornerRadius * pointScale)
    }
    private var effectiveCornerRadius: CGFloat { min(max(0,presentation.cornerRadius), min(selection.width,selection.height)/2) }
    var selectionPath: NSBezierPath { NSBezierPath(roundedRect:selection,xRadius:effectiveCornerRadius,yRadius:effectiveCornerRadius) }
    func updateToolbarSkin(_ skin: CaptureSkin) {
        settings.captureToolbarSkin = skin
        needsDisplay = true
    }

    private func refreshCursorAfterTextRecognition() {
        window?.invalidateCursorRects(for: self)
        guard let window, isTextSelectionActive, !textSelection.lines.isEmpty else { return }
        let pointer = NSEvent.mouseLocation
        if NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber {
            canvasCursor(at: convert(window.convertPoint(fromScreen: pointer), from: nil))?.set()
        }
    }

    /// Keep the gesture's native drag cursor until mouse-up, also when crossing another handle.
    private var activeDragCursor: NSCursor? {
        if textSelection.isDragging { return .iBeam }
        if let handle = shapeResize.activeHandle { return handle.cursor }
        guard isDraggingSelection else { return nil }
        if dragging < 0 { return .crosshair }
        if dragging == 8 { return .closedHand }
        if !dragging.isMultiple(of: 2) { return resizeCursor(forHandle: dragging) }
        // The active diagonal changes when the dragged corner passes its opposite edge.
        let anchorOnLeft = dragging == 0 || dragging == 6, anchorOnTop = dragging == 0 || dragging == 2
        let fixedX = anchorOnLeft ? original.maxX : original.minX, fixedY = anchorOnTop ? original.maxY : original.minY
        let x = resizeAnchor.x + pointer.x - start.x, y = resizeAnchor.y + pointer.y - start.y
        let onLeft = x == fixedX ? anchorOnLeft : x < fixedX
        let onTop = y == fixedY ? anchorOnTop : y < fixedY
        return onLeft == onTop ? ShapeResizeGeometry.Handle.topLeft.cursor : ShapeResizeGeometry.Handle.topRight.cursor
    }

    private var canvasToolCursor: NSCursor {
        if presentation.isColorPicking { return Self.eyedropperCursor }
        return toolCursor.cursor(document: document, pending: current)
    }

    private func canvasCursor(at point: CGPoint) -> NSCursor? {
        if let activeDragCursor { return activeDragCursor }
        guard bounds.contains(point), !isOverCaptureChrome(point), !textEditor.isEditing else { return nil }
        if !presentation.isColorPicking, let rect = shapeHandlesRect, let handle = ShapeResizeGeometry.handle(at: point, in: rect) { return handle.cursor }
        if !presentation.isColorPicking, document.tool == .select, let handle = resizeHandle(at: point) { return resizeCursor(forHandle: handle) }
        if selection.contains(point) {
            if !presentation.isColorPicking, let cursor = editingSelection.cursor(at: point, transform: assetToView) { return cursor }
            if isTextSelectionActive, selectionPath.contains(point), let rect = textSelectionImageRect,
               textSelection.isOverText(at: point, in: rect) { return .iBeam }
            return canvasToolCursor
        }
        return .crosshair
    }

    override func resetCursorRects() {
        if let activeDragCursor {
            addCursorRect(bounds, cursor: activeDragCursor)
            return
        }
        let area = selection.intersection(bounds)
        if !area.isEmpty {
            // A full-window crosshair can win where custom cursor rectangles overlap.
            let surrounding = [
                CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: area.minY - bounds.minY),
                CGRect(x: bounds.minX, y: area.maxY, width: bounds.width, height: bounds.maxY - area.maxY),
                CGRect(x: bounds.minX, y: area.minY, width: area.minX - bounds.minX, height: area.height),
                CGRect(x: area.maxX, y: area.minY, width: bounds.maxX - area.maxX, height: area.height)
            ]
            for rect in surrounding where !rect.isEmpty { addCursorRect(rect, cursor: .crosshair) }
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
        if !area.isEmpty {
            addCursorRect(area, cursor: canvasToolCursor)
            if isTextSelectionActive, let rect = textSelectionImageRect {
                for textRect in textSelection.hitRects(in: rect) {
                    let clipped = textRect.intersection(area)
                    if !clipped.isEmpty { addCursorRect(clipped, cursor: .iBeam) }
                }
            }
        }
        // With the selection tool, edges and handles show the matching resize cursor.
        if !presentation.isColorPicking, !selection.isEmpty, document.tool == .select {
            for index in [1, 3, 5, 7] { if let strip = edgeHitRect(index) { addCursorRect(strip, cursor: resizeCursor(forHandle: index)) } }
            for (index, box) in handleRects.enumerated() {
                guard let box else { continue }
                for region in handleHitRects(index, at: CGPoint(x: box.midX, y: box.midY)) {
                    addCursorRect(region, cursor: resizeCursor(forHandle: index))
                }
            }
        }
        if !presentation.isColorPicking, let rect = shapeHandlesRect {
            for region in ShapeResizeGeometry.cursorRegions(in: rect) { addCursorRect(region.rect, cursor: region.handle.cursor) }
        }
        for child in subviews where !child.isHidden && (child.identifier?.rawValue.hasPrefix("capture-") ?? false) {
            addCursorRect(child.frame, cursor: .arrow)
        }
    }
    private var handles: [CGPoint] { [CGPoint(x:selection.minX,y:selection.minY),CGPoint(x:selection.midX,y:selection.minY),CGPoint(x:selection.maxX,y:selection.minY),CGPoint(x:selection.maxX,y:selection.midY),CGPoint(x:selection.maxX,y:selection.maxY),CGPoint(x:selection.midX,y:selection.maxY),CGPoint(x:selection.minX,y:selection.maxY),CGPoint(x:selection.minX,y:selection.midY)] }
    /// Square side or glass stroke length, shrunk for small selections.
    private var handleSide: CGFloat {
        let maximum: CGFloat = settings.captureToolbarSkin == .glass ? 10 : 8
        return min(maximum, max(5, min(selection.width, selection.height) / 4))
    }
    private func showsHandle(_ index: Int) -> Bool {
        guard !index.isMultiple(of: 2) else { return true }
        // The rounded outlines at the ends of glass strokes need extra clearance.
        let minimumEdge = handleSide * 3 + (settings.captureToolbarSkin == .glass ? 9 : 6)
        return (index == 1 || index == 5 ? selection.width : selection.height) >= minimumEdge
    }
    /// Midpoints are omitted when the edge is too short to separate them from the corners.
    var handleRects: [CGRect?] {
        let side = handleSide
        return handles.enumerated().map { index, center in
            guard showsHandle(index) else { return nil }
            return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }
    }
    private var handleReach: CGFloat { max(7, handleSide / 2 + 4) }
    private var cornerReach: CGFloat {
        settings.captureToolbarSkin == .glass ? max(handleReach, handleSide + 2.5) : handleReach
    }
    private func handleHitRects(_ index: Int, at center: CGPoint) -> [CGRect] {
        guard showsHandle(index) else { return [] }
        let reach = handleReach
        let box = CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
        guard settings.captureToolbarSkin == .glass else { return [box] }
        if !index.isMultiple(of: 2) {
            guard let edge = edgeHitRect(index, band: reach) else { return [] }
            return [box.intersection(edge)]
        }
        // Cover both rounded tips of the L without taking more of the movable interior.
        let length = cornerReach
        let x = index == 0 || index == 6 ? center.x : center.x - length
        let y = index == 0 || index == 2 ? center.y : center.y - length
        return [box, CGRect(x: x, y: center.y - 4, width: length, height: 8),
                CGRect(x: center.x - 4, y: y, width: 8, height: length)]
    }
    /// Thin strips along each edge (between the corners) that resize that edge.
    private func edgeHitRect(_ index: Int, band: CGFloat = 4) -> CGRect? {
        let r = selection, corner = cornerReach
        switch index {
        case 1: return r.width > corner * 2 ? CGRect(x: r.minX + corner, y: r.minY - band, width: r.width - corner * 2, height: band * 2) : nil
        case 5: return r.width > corner * 2 ? CGRect(x: r.minX + corner, y: r.maxY - band, width: r.width - corner * 2, height: band * 2) : nil
        case 7: return r.height > corner * 2 ? CGRect(x: r.minX - band, y: r.minY + corner, width: band * 2, height: r.height - corner * 2) : nil
        case 3: return r.height > corner * 2 ? CGRect(x: r.maxX - band, y: r.minY + corner, width: band * 2, height: r.height - corner * 2) : nil
        default: return nil
        }
    }
    func resizeHandle(at point: CGPoint) -> Int? {
        guard !selection.isEmpty else { return nil }
        let anchors = handles
        let hit = anchors.indices.filter { index in
            handleHitRects(index, at: anchors[index]).contains { $0.contains(point) }
        }.min {
            hypot(anchors[$0].x - point.x, anchors[$0].y - point.y) < hypot(anchors[$1].x - point.x, anchors[$1].y - point.y)
        }
        return hit ?? [1, 3, 5, 7].first { edgeHitRect($0)?.contains(point) == true }
    }
    /// Resize cursor for each handle: ↔ for left/right, ↕ for top/bottom,
    /// diagonal for corners (the view is flipped, so minY is the top).
    private func resizeCursor(forHandle index: Int) -> NSCursor {
        ShapeResizeGeometry.Handle.allCases[index].cursor
    }
    private static let catHandle = SkinResources.url("cat-handle", extension: "svg").flatMap(NSImage.init(contentsOf:))
    private var selectionBorder: CaptureSelectionBorder {
        CaptureSelectionBorder(skin: settings.captureToolbarSkin, hex: settings.captureSelectionColor)
    }

    private func strokeSelection(_ border: NSBezierPath) {
        selectionBorder.draw { color, width in
            color.setStroke()
            border.lineWidth = width
            border.stroke()
        }
    }

    private func drawGlassHandle(at center: CGPoint, index: Int, size: CGFloat) {
        let path = NSBezierPath()
        let corner = index.isMultiple(of: 2)
        if corner {
            let dx = index == 0 || index == 6 ? size : -size
            let dy = index == 0 || index == 2 ? size : -size
            path.move(to: CGPoint(x: center.x + dx, y: center.y))
            path.line(to: center)
            path.line(to: CGPoint(x: center.x, y: center.y + dy))
        } else {
            let dx = index == 1 || index == 5 ? size / 2 : 0
            let dy = dx == 0 ? size / 2 : 0
            path.move(to: CGPoint(x: center.x - dx, y: center.y - dy))
            path.line(to: CGPoint(x: center.x + dx, y: center.y + dy))
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let stroke = max(2, size / 4)
        NSColor.black.withAlphaComponent(0.57).setStroke()
        path.lineWidth = stroke + 1.7
        path.stroke()
        selectionBorder.color.setStroke()
        path.lineWidth = stroke
        path.stroke()
    }
    private func drawSelectionHandles() {
        let color = selectionBorder.color
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let light = rgb.redComponent * 0.2126 + rgb.greenComponent * 0.7152 + rgb.blueComponent * 0.0722 > 0.8
        // A contrasting outline keeps the squares visible on any screenshot.
        let outline = light ? NSColor.black.withAlphaComponent(0.55) : NSColor.white
        for (index, box) in handleRects.enumerated() {
            guard let box else { continue }
            let center = CGPoint(x: box.midX, y: box.midY)
            if settings.captureToolbarSkin == .glass {
                drawGlassHandle(at: center, index: index, size: min(box.width, min(selection.width, selection.height) / 2))
            } else if settings.captureToolbarSkin == .cat, index.isMultiple(of: 2), let face = Self.catHandle {
                let size = min(box.width * 1.55, min(selection.width, selection.height) / 2)
                let rect = CGRect(x: center.x-size/2, y: center.y-size/2, width: size, height: size)
                face.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let square = NSBezierPath(roundedRect: box, xRadius: 1.5, yRadius: 1.5)
                color.setFill()
                square.fill()
                (settings.captureToolbarSkin == .cat ? NSColor.brown : outline).setStroke()
                square.lineWidth = 1
                square.stroke()
            }
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isImageReady else {
            CaptureWindow.waitingForSnapshotFill.setFill()
            dirtyRect.fill(using: .copy)
            return
        }
        if baseWrapper == nil { baseWrapper = NSImage(cgImage:image,size:bounds.size) }
        baseWrapper?.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        if !selection.isEmpty {
            // Compose the other marks once while the latest shape or stroke changes.
            let live = current == nil ? (shapeResize.draft(in: document) ?? document.liveAdjustedMark) : nil
            if let live {
                if cachedLiveID != live.id {
                    let others = document.marks.dropLast().filter { $0.id != textEditor.editingMarkID }
                    cached = others.isEmpty ? nil : ImageRenderer.render(image: image, marks: Array(others))
                    cachedWrapper = cached.map { NSImage(cgImage:$0,size:bounds.size) }
                    cachedLiveID = live.id; cachedRevision = -1
                }
            } else if cachedRevision != document.revision || cachedLiveID != nil {
                let visibleMarks = document.marks.filter { $0.id != textEditor.editingMarkID }
                // Without marks the selection shows the base image already drawn.
                cached = visibleMarks.isEmpty ? nil : ImageRenderer.render(image: image, marks: visibleMarks)
                cachedWrapper = cached.map { NSImage(cgImage:$0,size:bounds.size) }
                cachedRevision = document.revision; cachedLiveID = nil
            }
            NSGraphicsContext.saveGraphicsState(); selectionPath.addClip()
            cachedWrapper?.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
            if let draft = editingSelection.draft,
               let mark = document.marks.first(where: { $0.id == draft.id }) {
                let area = ImageRenderer.paintedBounds(mark).union(ImageRenderer.paintedBounds(draft)).integral
                    .intersection(CGRect(origin: .zero, size: document.size))
                let layers = document.marks.map { $0.id == draft.id ? draft : $0 }
                if let patch = ImageRenderer.renderSlice(image: image, marks: layers, rect: area) {
                    NSImage(cgImage: patch, size: area.size).draw(in: area.applying(assetToView), from: .zero,
                        operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            // A drag updates only the mark's own region, never the full display.
            if let overlay = current ?? live, let preview = inProgressPreview(overlay) {
                NSImage(cgImage:preview.image,size:preview.rect.size).draw(in:preview.rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
            }
            if let translationOverlay, presentation.isTranslationOverlayVisible, let pixels = selectedPixelRect {
                let rect = pixels.applying(assetToView)
                translationOverlay.draw(in: rect, layout: translationLayout(for: translationOverlay, size: rect.size))
            }
            if isTextSelectionActive, let rect = textSelectionImageRect {
                textSelection.draw(in: rect)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let highlighted = highlightedWindow
        // Dim the display while choosing a region. A settled selection uses
        // the full desktop brightness, including during moves and resizes.
        let drawingNewSelection = isDraggingSelection && dragging < 0
        if selection.width < 2 || selection.height < 2 || drawingNewSelection {
            let dim = NSBezierPath(rect: bounds)
            if !selection.isEmpty { dim.append(selectionPath) }
            else if let highlighted { dim.appendRect(highlighted.rect) }
            dim.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.36).setFill()
            dim.fill()
        }
        if !selection.isEmpty {
            strokeSelection(selectionPath)
            if !presentation.isColorPicking, document.tool == .select { drawSelectionHandles() }
            if let rect = shapeHandlesRect { ShapeResizeGeometry.drawHandles(in: rect) }
            if !presentation.isColorPicking { editingSelection.draw(transform: assetToView) }
            privacyReview.draw()
            if settings.captureInfo || !feedback.isEmpty, let pixels = CaptureGeometry.pixelRect(selection,viewSize:bounds.size,imageSize:document.size) {
                let text = feedback.isEmpty ? "\(Int(pixels.minX)),\(Int(pixels.minY))  \(Int(pixels.width)) × \(Int(pixels.height)) px" : feedback
                drawLabel(text,at:CGPoint(x:selection.minX,y:max(8,selection.minY-29)))
            }
        } else {
            if let highlighted { drawWindowHighlight(highlighted) }
            drawLabel(detectedWindows.isEmpty ? "拖动框选 · Esc 退出" : "拖动框选或单击窗口 · Esc 退出",at:CGPoint(x:bounds.midX,y:24),centered:true)
        }
        if settings.captureMagnifier && (selection.isEmpty || isDraggingSelection) { drawMagnifier() }
        if let colorPreview, colorPreview.frame.intersects(dirtyRect) { drawColorPreview(colorPreview) }
    }
    private func drawLabel(_ text: String,at anchor: CGPoint,centered: Bool = false) {
        let cat = settings.captureToolbarSkin == .cat
        let ink = cat ? NSColor(srgbRed: 0.31, green: 0.20, blue: 0.13, alpha: 1) : .white
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: ink]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let iconSpace: CGFloat = cat ? 15 : 0
        let width = textSize.width + iconSpace
        let x = min(max(13, centered ? anchor.x - width/2 : anchor.x), bounds.width - width - 13)
        let label = CGRect(x: x - 5, y: anchor.y - 4, width: width + 10, height: textSize.height + 8)
        (cat ? NSColor(srgbRed: 1, green: 0.91, blue: 0.77, alpha: 0.97) : NSColor.black.withAlphaComponent(0.65)).setFill()
        NSBezierPath(roundedRect: label, xRadius: cat ? 6 : 4, yRadius: cat ? 6 : 4).fill()
        if cat {
            Self.catHandle?.draw(in: CGRect(x: x, y: label.midY - 5.5, width: 11, height: 11), from: .zero,
                                 operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        (text as NSString).draw(at: CGPoint(x: x + iconSpace, y: anchor.y), withAttributes: attrs)
    }
    func magnifierFrame(at p: CGPoint) -> CGRect {
        CGRect(x: p.x+122 < bounds.width ? p.x+23 : p.x-122, y: p.y+130 < bounds.height ? p.y+23 : p.y-130, width: 96, height: 96)
    }
    /// The 16 × 16 pixel sample and where its on-screen part lands in the
    /// magnifier. Near a display edge the missing part stays empty instead of
    /// stretching the remaining pixels away from the crosshair.
    func magnifierSample(at p: CGPoint) -> (pixels: CGRect, destination: CGRect)? {
        let target = magnifierFrame(at: p), asset = pixelPoint(p)
        let sample = CGRect(x: floor(asset.x) - 8, y: floor(asset.y) - 8, width: 16, height: 16)
        let visible = sample.intersection(CGRect(origin: .zero, size: document.size))
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let scale = target.width / sample.width
        return (visible, CGRect(x: target.minX + (visible.minX - sample.minX) * scale, y: target.minY + (visible.minY - sample.minY) * scale,
                                width: visible.width * scale, height: visible.height * scale))
    }
    private func invalidateMagnifier(at p: CGPoint) {
        guard p != .zero else { return }
        setNeedsDisplay(magnifierFrame(at: p).insetBy(dx: -6, dy: -6))
    }
    private func drawMagnifier() {
        guard pointer != .zero, let sample = magnifierSample(at: pointer), let piece = image.cropping(to: sample.pixels) else { return }
        let target = magnifierFrame(at: pointer)
        NSColor.windowBackgroundColor.setFill(); NSBezierPath(roundedRect:target.insetBy(dx:-3,dy:-3),xRadius:5,yRadius:5).fill()
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current?.imageInterpolation = .none; NSImage(cgImage:piece,size:sample.destination.size).draw(in:sample.destination,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil); NSGraphicsContext.restoreGraphicsState()
        NSColor.systemBlue.setStroke(); let cross = NSBezierPath(); cross.move(to:CGPoint(x:target.midX,y:target.minY)); cross.line(to:CGPoint(x:target.midX,y:target.maxY)); cross.move(to:CGPoint(x:target.minX,y:target.midY)); cross.line(to:CGPoint(x:target.maxX,y:target.midY)); cross.lineWidth = 1; cross.stroke()
    }
    private func pixelPoint(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x*document.size.width/bounds.width,y:p.y*document.size.height/bounds.height) }
    var assetToView: CGAffineTransform {
        CGAffineTransform(scaleX: bounds.width / document.size.width, y: bounds.height / document.size.height)
    }
    private var shapeHandlesRect: CGRect? {
        guard !presentation.isColorPicking, isImageReady, current == nil, !isDraggingSelection else { return nil }
        return shapeResize.handlesRect(in: document, assetToView: assetToView, bounds: selection)
    }
    private func isOverCaptureChrome(_ point: CGPoint) -> Bool {
        subviews.contains { !$0.isHidden && ($0.identifier?.rawValue.hasPrefix("capture-") ?? false) && $0.frame.contains(point) }
    }
    func setColorPicking(_ active: Bool) {
        guard active != presentation.isColorPicking else { return }
        if active {
            hideTranslationHint()
            textSelection.clearSelection()
            guard isImageReady, !presentation.isRefreshing, selection.width >= 2, selection.height >= 2 else { return }
            commitTextEditing()
            presentation.isRadiusPopoverPresented = false
            focusForKeyboard()
        }
        presentation.isColorPicking = active
        feedback = ""
        if !active { colorSampler = nil; prepareTextSelection() }
        updateColorPreview(at: active ? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } : nil)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func sampledColor(at point: CGPoint) -> (value: String, color: NSColor)? {
        guard presentation.isColorPicking, isImageReady, !presentation.isRefreshing,
              bounds.contains(point), selectionPath.contains(point), !isOverCaptureChrome(point) else { return nil }
        if colorSampler == nil {
            // Use the visible annotation composite, without interface chrome or the eyedropper itself.
            let rendered = document.marks.isEmpty ? image : document.flattened()
            guard let rendered else { return nil }
            colorSampler = CapturePixelSampler(image: rendered)
        }
        let pixel = pixelPoint(point)
        guard let color = colorSampler?.color(atPixelX: Int(floor(pixel.x)), y: Int(floor(pixel.y))),
              let value = settings.colorValueFormat.string(for: color) else { return nil }
        return (value, color)
    }

    private static let colorPreviewAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor
    ]

    func updateColorPreview(at point: CGPoint?) {
        if let old = colorPreview?.frame { setNeedsDisplay(old.insetBy(dx: -2, dy: -2)) }
        colorPreview = nil
        guard let point, let sample = sampledColor(at: point) else { return }
        let textWidth = (sample.value as NSString).size(withAttributes: Self.colorPreviewAttributes).width
        let width = ceil(textWidth) + 32, height: CGFloat = 26, offset: CGFloat = 22
        let x = point.x + offset + width <= bounds.maxX - 8 ? point.x + offset : point.x - offset - width
        let y = point.y + offset + height <= bounds.maxY - 8 ? point.y + offset : point.y - offset - height
        let frame = CGRect(x: max(bounds.minX + 8, x), y: max(bounds.minY + 8, y), width: width, height: height)
        colorPreview = (sample.value, sample.color, frame)
        setNeedsDisplay(frame.insetBy(dx: -2, dy: -2))
    }

    private func drawColorPreview(_ preview: (value: String, color: NSColor, frame: CGRect)) {
        let frame = preview.frame
        let background = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        NSColor.windowBackgroundColor.setFill(); background.fill()
        NSColor.separatorColor.setStroke(); background.stroke()
        let swatchRect = CGRect(x: frame.minX + 7, y: frame.midY - 6, width: 12, height: 12)
        let swatch = NSBezierPath(roundedRect: swatchRect, xRadius: 3, yRadius: 3)
        preview.color.setFill(); swatch.fill()
        NSColor.separatorColor.setStroke(); swatch.stroke()
        let attributes = Self.colorPreviewAttributes
        let height = (preview.value as NSString).size(withAttributes: attributes).height
        (preview.value as NSString).draw(at: CGPoint(x: swatchRect.maxX + 6, y: frame.midY - height / 2), withAttributes: attributes)
    }

    private static let eyedropperCursor: NSCursor = {
        let size = CGSize(width: 28, height: 28)
        let hotspot = CGPoint(x: 4, y: 24)
        let outline = InterfaceIcons.image(symbol: "eyedropper", size: 21, color: .white)
        let icon = InterfaceIcons.image(symbol: "eyedropper", size: 21, color: .black)
        let image = NSImage(size: size, flipped: true) { _ in
            let rect = CGRect(x: 3, y: 1, width: 21, height: 21)
            for offset in [CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 0, y: 1)] {
                outline.draw(in: rect.offsetBy(dx: offset.x, dy: offset.y), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let point = NSBezierPath(ovalIn: CGRect(x: hotspot.x - 1.5, y: hotspot.y - 1.5, width: 3, height: 3))
            NSColor.white.setStroke(); point.stroke()
            NSColor.black.setFill(); point.fill()
            return true
        }
        return NSCursor(image: image, hotSpot: hotspot)
    }()
    private func updateAnnotationHover(at point: CGPoint) {
        toolCursor.moved(to: point)
        guard isImageReady else { return }
        if updateTranslationHover(at: point) { return }
        canvasCursor(at: point)?.set()
    }
    override func mouseEntered(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if presentation.isColorPicking { updateColorPreview(at: point) }
        else { updateAnnotationHover(at: point) }
    }
    override func mouseMoved(with event: NSEvent) {
        let previous = pointer
        pointer = convert(event.locationInWindow,from:nil)
        if presentation.isColorPicking { updateColorPreview(at: pointer); return }
        updateAnnotationHover(at: pointer)
        if !isDraggingSelection { setHoveredWindow(windowIndex(at: pointer)) }
        // Only the magnifier follows the pointer; redraw its old and new area.
        guard selection.isEmpty, isImageReady, settings.captureMagnifier else { return }
        invalidateMagnifier(at: previous); invalidateMagnifier(at: pointer)
    }
    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isImageReady, current == nil, !isDraggingSelection, !shapeResize.isResizing, !textEditor.isEditing,
              !presentation.isColorPicking,
              !presentation.isRadiusPopoverPresented, selection.contains(point), !isOverCaptureChrome(point),
              document.adjustAnnotationSize(with: event) else {
            super.scrollWheel(with: event)
            return
        }
        window?.invalidateCursorRects(for: self)
        toolCursor.cursor(document: document, pending: nil).set()
    }
    override func mouseExited(with event: NSEvent) {
        hideTranslationHint()
        // Leaving for another display must not leave a stale magnifier behind.
        if presentation.isColorPicking { updateColorPreview(at: nil) }
        toolCursor.moved(to: convert(event.locationInWindow, from: nil))
        guard !isDraggingSelection, !shapeResize.isResizing, !textSelection.isDragging, current == nil else { return }
        setHoveredWindow(nil)
        invalidateMagnifier(at: pointer); pointer = .zero
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        hideTranslationHint()
        let point = convert(event.locationInWindow, from: nil)
        guard !isOverCaptureChrome(point), !presentation.isColorPicking, !textEditor.isEditing else { return nil }
        if let menu = editingSelection.menu(at: point, in: document, transform: assetToView, bounds: selection) {
            textSelection.clearSelection()
            focusForKeyboard(); needsDisplay = true
            return menu
        }
        needsDisplay = true
        return translationMenu(for: event) ?? textSelectionMenu(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        pendingParagraphClick = nil
        hideTranslationHint()
        let point = convert(event.locationInWindow,from:nil)
        // SwiftUI may forward presses on padding, disabled controls or icon
        // holes to its parent. Chrome never starts a canvas selection gesture.
        guard !isOverCaptureChrome(point) else { return }
        if presentation.isRadiusPopoverPresented { presentation.isRadiusPopoverPresented = false; return }
        if presentation.isColorPicking {
            guard let sample = sampledColor(at: point) else { return }
            focusForKeyboard()
            feedback = onCopySampledColor?(sample.value) == true ? "已复制 \(sample.value)" : "写入剪贴板失败"
            needsDisplay = true
            return
        }
        privacyReview.afterCleanScan = nil
        if privacyReview.toggle(at: point) { focusForKeyboard(); return }
        start = point; pointer = start; feedback = ""
        if document.tool == .text && selection.contains(start) {
            window?.makeKeyAndOrderFront(nil)
            textEditor.begin(at: start, pixelScale: document.size.width / bounds.width, allowedRect: selection, cornerRadius: effectiveCornerRadius)
            return
        }
        textEditor.commit(); focusForKeyboard()
        if document.tool == .select, resizeHandle(at: start) == nil,
           editingSelection.begin(at: start, in: document, transform: assetToView, bounds: selection) {
            textSelection.clearSelection()
            feedback = "拖动标注或手柄调整 · 右键改色 · Delete 删除"
            needsDisplay = true
            return
        }
        editingSelection.clear()
        pendingParagraphClick = translationHit(at: start)?.index
        if pendingParagraphClick == nil, isTextSelectionActive, resizeHandle(at: start) == nil,
           selectionPath.contains(start), let rect = textSelectionImageRect,
           textSelection.begin(at: start, clickCount: event.clickCount,
                               shift: event.modifierFlags.contains(.shift), in: rect) {
            activeDragCursor?.set()
            needsDisplay = true
            return
        }
        if textSelection.hasSelection {
            textSelection.clearSelection()
            needsDisplay = true
        }
        if pendingParagraphClick == nil && event.clickCount == 2 && document.tool == .select && selection.contains(start) { onComplete?(); return }
        if document.tool != .select && !selection.isEmpty {
            if isImageReady, shapeResize.begin(at: start, in: document, assetToView: assetToView, bounds: selection) {
                activeDragCursor?.set()
                return
            }
            guard selection.contains(start) else { return }
            current = document.makeMark(at: pixelPoint(start), pixelScale: document.size.width / bounds.width)
            if current?.tool == .pen {
                penStroke = PenStrokeConstraint()
                penStroke.setShift(event.modifierFlags.contains(.shift), lastPoint: current?.points.last)
            }
            if current?.tool == .number {
                toolCursor.cursor(document: document, pending: current).set()
                window?.invalidateCursorRects(for: self)
                needsDisplay = true
            }
            return
        }
        // With no selection yet, a press on a window may become a click that
        // selects it; moving beyond the slop turns it into a normal drag.
        pendingWindowClick = selection.isEmpty ? windowIndex(at: start) : nil
        original = selection; dragging = resizeHandle(at: start) ?? (selection.contains(start) ? 8 : -1)
        if (0..<8).contains(dragging) { resizeAnchor = handles[dragging] }
        if selection.isEmpty { dragging = -1 }
        if dragging == -1 { clearTranslationOverlay(); invalidateTextSelection(); selection = CGRect(origin:start,size:.zero) }
        isDraggingSelection = true; needsDisplay = true
        activeDragCursor?.set()
    }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow,from:nil), point = CGPoint(x:min(bounds.width,max(0,p.x)),y:min(bounds.height,max(0,p.y))); pointer = point
        if presentation.isColorPicking { updateColorPreview(at: p); return }
        if editingSelection.isDragging {
            editingSelection.update(at: p, transform: assetToView, shift: event.modifierFlags.contains(.shift))
            needsDisplay = true
            return
        }
        if textSelection.isDragging {
            if let rect = textSelectionImageRect {
                let clamped = CGPoint(x: min(selection.maxX, max(selection.minX, p.x)),
                                      y: min(selection.maxY, max(selection.minY, p.y)))
                textSelection.update(at: clamped, in: rect)
            }
            if bounds.contains(p) { activeDragCursor?.set() }
            needsDisplay = true
            return
        }
        if shapeResize.isResizing {
            shapeResize.update(at: p, shift: event.modifierFlags.contains(.shift))
            if bounds.contains(p) { activeDragCursor?.set() }
            needsDisplay = true
            return
        }
        if let tool = current?.tool {
            if tool == .pen {
                updatePen(at: point, shift: event.modifierFlags.contains(.shift))
            } else {
                let sample = clippedPixelPoint(point)
                if current?.isBrush == true { current?.points.append(sample) }
                else { current?.points[1] = sample }
            }
            needsDisplay = true
            return
        }
        guard isDraggingSelection else { return }
        if pendingParagraphClick != nil {
            guard hypot(point.x - start.x, point.y - start.y) > Self.windowClickSlop else { return }
            pendingParagraphClick = nil
        }
        if pendingWindowClick != nil {
            guard hypot(point.x - start.x, point.y - start.y) > Self.windowClickSlop else { return }
            pendingWindowClick = nil; setHoveredWindow(nil)
        }
        if dragging == 8 { selection.origin = CGPoint(x:min(bounds.width-original.width,max(0,original.minX+point.x-start.x)),y:min(bounds.height-original.height,max(0,original.minY+point.y-start.y))) }
        else if dragging >= 0 {
            // Dragging anywhere along a longer handle preserves the pointer's
            // offset from the edge instead of snapping the edge to the pointer.
            let edge = CGPoint(x:min(bounds.width,max(0,resizeAnchor.x+point.x-start.x)),
                               y:min(bounds.height,max(0,resizeAnchor.y+point.y-start.y)))
            var x1=original.minX,y1=original.minY,x2=original.maxX,y2=original.maxY
            if [0,6,7].contains(dragging) { x1=edge.x }; if [2,3,4].contains(dragging) { x2=edge.x }; if [0,1,2].contains(dragging) { y1=edge.y }; if [4,5,6].contains(dragging) { y2=edge.y }
            selection=CGRect(x:min(x1,x2),y:min(y1,y2),width:abs(x2-x1),height:abs(y2-y1))
        } else { selection=CGRect(x:min(start.x,point.x),y:min(start.y,point.y),width:abs(start.x-point.x),height:abs(start.y-point.y)) }
        if selection != original { clearTranslationOverlay(); invalidateTextSelection(); privacyReview.reset() }
        if bounds.contains(p) { activeDragCursor?.set() }
        needsDisplay = true; onChange?()
    }
    override func mouseUp(with event: NSEvent) {
        if editingSelection.isDragging {
            editingSelection.update(at: convert(event.locationInWindow, from: nil), transform: assetToView,
                                    shift: event.modifierFlags.contains(.shift))
            editingSelection.finish(); needsDisplay = true
            return
        }
        if textSelection.isDragging {
            textSelection.finish()
            feedback = textSelection.hasSelection ? "已选文字 · ⌘C 或右键复制" : ""
            let point = convert(event.locationInWindow, from: nil)
            canvasCursor(at: point)?.set()
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
            return
        }
        if presentation.isColorPicking { return }
        let point = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        if shapeResize.isResizing {
            shapeResize.update(at: point, shift: shift)
            if let mark = shapeResize.finish(in: document) { document.replace(mark) }
            canvasCursor(at: point)?.set()
            window?.invalidateCursorRects(for: self); needsDisplay = true
            return
        }
        if current?.tool == .pen { updatePen(at: point, shift: shift) }
        if let mark = current {
            current = nil
            toolCursor.didPlace(mark, at: point)
            if mark.tool == .number || mark.isBrush || mark.points.count > 2 || mark.rect.width > 1 || mark.rect.height > 1 { document.append(mark) }
            if mark.tool == .number { updateAnnotationHover(at: point) }
        }
        if let index = pendingWindowClick, index < detectedWindows.count {
            selection = detectedWindows[index].rect; hoveredWindow = nil
        }
        pendingWindowClick = nil
        isDraggingSelection = false; needsDisplay = true; onChange?()
        if let index = pendingParagraphClick, translationHit(at: point)?.index == index,
           hypot(point.x - start.x, point.y - start.y) <= Self.windowClickSlop {
            copyParagraph(index: index)
        }
        pendingParagraphClick = nil
        canvasCursor(at: point)?.set()
        window?.invalidateCursorRects(for: self)
        onSelectionCommitted?()
    }
    override func flagsChanged(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        if shapeResize.isResizing {
            shapeResize.updateShift(shift); needsDisplay = true
        } else if current?.tool == .pen {
            penStroke.setShift(shift, lastPoint: current?.points.last)
        } else {
            super.flagsChanged(with: event)
        }
    }
    private func clippedPixelPoint(_ point: CGPoint) -> CGPoint {
        pixelPoint(CGPoint(x: min(selection.maxX, max(selection.minX, point.x)),
                           y: min(selection.maxY, max(selection.minY, point.y))))
    }
    private func updatePen(at point: CGPoint, shift: Bool) {
        let sample = clippedPixelPoint(point)
        let pixelBounds = selection.applying(assetToView.inverted())
        penStroke.append(sample, shift: shift, bounds: pixelBounds, to: &current!.points)
    }
}
