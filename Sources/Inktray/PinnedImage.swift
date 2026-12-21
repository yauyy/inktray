import AppKit
import UniformTypeIdentifiers

@MainActor struct PinnedWindowZoom {
    private var requestedFrame: CGRect?
    private var displayedFrame: CGRect?

    static func isVerticalScroll(_ event: NSEvent) -> Bool {
        event.momentumPhase.isEmpty && abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
    }

    @discardableResult
    mutating func scroll(_ window: NSWindow, originalSize: CGSize, deltaY: CGFloat, precise: Bool,
                       directionInverted: Bool, anchor: CGPoint?) -> Bool {
        let physicalDelta = directionInverted ? -deltaY : deltaY
        guard physicalDelta.isFinite, abs(physicalDelta) > 0.0001, originalSize.width > 0 else { return false }
        let factor = precise ? exp(min(120, max(-120, physicalDelta)) * 0.005) : pow(1.08, min(6, max(-6, physicalDelta)))
        let displayed = window.frame
        // AppKit rounds the actual window to whole points. Keep the requested
        // frame between wheel events so that rounding doesn't move the anchor.
        let reference = displayed == displayedFrame ? requestedFrame ?? displayed : displayed
        let screenAnchor = anchor.map { CGPoint(x: displayed.minX + $0.x, y: displayed.minY + $0.y) }
        return resize(window, originalSize: originalSize, scale: reference.width / originalSize.width * factor,
                      from: reference, screenAnchor: screenAnchor)
    }

    @discardableResult
    mutating func resize(_ window: NSWindow, originalSize: CGSize, scale: CGFloat) -> Bool {
        resize(window, originalSize: originalSize, scale: scale, from: window.frame, screenAnchor: nil)
    }

    private mutating func resize(_ window: NSWindow, originalSize: CGSize, scale requested: CGFloat,
                                from frame: CGRect, screenAnchor: CGPoint?) -> Bool {
        guard originalSize.width > 0, originalSize.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let available = window.screen?.frame ?? frame
        let limit = min(4, available.width / originalSize.width, available.height / originalSize.height)
        let scale = min(limit, max(0.2, requested))
        let size = CGSize(width: originalSize.width * scale, height: originalSize.height * scale)
        let x = screenAnchor.map { min(1, max(0, ($0.x - frame.minX) / frame.width)) } ?? 0.5
        let y = screenAnchor.map { min(1, max(0, ($0.y - frame.minY) / frame.height)) } ?? 0.5
        let origin = CGPoint(x: frame.minX + x * (frame.width - size.width),
                             y: frame.minY + y * (frame.height - size.height))
        let resized = CGRect(x: min(available.maxX - size.width, max(available.minX, origin.x)),
                             y: min(available.maxY - size.height, max(available.minY, origin.y)),
                             width: size.width, height: size.height)
        let before = window.frame
        if resized != before && (resized != requestedFrame || before != displayedFrame) {
            window.setFrame(resized, display: true)
        }
        requestedFrame = resized; displayedFrame = window.frame
        return window.frame != before
    }
}

/// Each pin owns a flattened snapshot; later captures and edits cannot change it.
@MainActor final class PinnedImageStore {
    private(set) var items: [UUID: PinnedImageController] = [:]
    var onRecognize: ((CGImage, Bool) -> Void)?
    var onOpenSettings: ((NSScreen?) -> Void)?
    var shouldConfirmClose: () -> Bool = { true }
    var disableCloseConfirmation: () -> Void = {}
    private(set) var appearance = PinAppearance()

    func updateAppearance(_ value: PinAppearance) {
        let normalized = value.normalized
        guard appearance != normalized else { return }
        appearance = normalized
        for item in items.values { item.applyAppearance(appearance) }
    }

    @discardableResult func pin(_ image: CGImage, at frame: CGRect) -> PinnedImageController {
        let item = PinnedImageController(image: image, frame: frame, appearance: appearance)
        item.onClose = { [weak self] id in self?.items[id] = nil }
        item.onRecognize = { [weak self] image, translate in self?.onRecognize?(image, translate) }
        item.onOpenSettings = { [weak self] screen in self?.onOpenSettings?(screen) }
        item.shouldConfirmClose = { [weak self] in self?.shouldConfirmClose() ?? true }
        item.disableCloseConfirmation = { [weak self] in self?.disableCloseConfirmation() }
        items[item.id] = item
        item.show()
        return item
    }

    func closeAll() {
        for item in Array(items.values) { item.closeWithoutConfirmation() }
    }
}

@MainActor final class PinnedImageController: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let id = UUID()
    let image: CGImage
    let panel: PinnedImagePanel
    let originalSize: CGSize
    private let imageView: PinnedImageView
    private(set) var isLocked = false
    var onClose: ((UUID) -> Void)?
    var onRecognize: ((CGImage, Bool) -> Void)?
    var onOpenSettings: ((NSScreen?) -> Void)?
    var onEdit: ((CGImage) -> Bool)?
    var shouldConfirmClose: () -> Bool = { true }
    var disableCloseConfirmation: () -> Void = {}
    private(set) var appearance: PinAppearance
    private(set) var isExporting = false
    private static weak var latestCopySource: PinnedImageController?
    private var exportTask: Task<Void, Never>?
    private var savePanel: NSSavePanel?
    private var isClosed = false
    private var isConfirmingClose = false
    private var zoom = PinnedWindowZoom()

    init(image: CGImage, frame: CGRect, appearance: PinAppearance = PinAppearance()) {
        self.image = image
        self.appearance = appearance.normalized
        originalSize = frame.size
        panel = PinnedImagePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        imageView = PinnedImageView(frame: CGRect(origin: .zero, size: frame.size))
        super.init()
        panel.title = "贴图 · \(image.width) × \(image.height)"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = self.appearance.shadowEnabled
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.pin = self
        imageView.pin = self
        imageView.image = NSImage(cgImage: image, size: frame.size)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.setAccessibilityElement(true)
        imageView.setAccessibilityLabel("悬浮贴图，\(image.width) × \(image.height) 像素")
        imageView.setAccessibilityHelp("拖动移动；选中时滚动滚轮缩放；右键打开操作菜单；Esc 关闭当前贴图。")
        panel.contentView = imageView
    }

    func show() { guard !isClosed else { return }; panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(imageView) }
    @objc func close() {
        guard !isClosed, !isConfirmingClose, panel.attachedSheet == nil else { return }
        guard shouldConfirmClose() else { closeWithoutConfirmation(); return }
        imageView.endDrag(restoreHover: false)
        isConfirmingClose = true
        PinCloseConfirmation.present(for: panel, kind: .image) { [weak self] action, suppress in
            guard let self, !isClosed else { return }
            isConfirmingClose = false
            guard case .close = action else { return }
            if suppress { disableCloseConfirmation() }
            closeWithoutConfirmation()
        }
    }
    func closeWithoutConfirmation() {
        guard !isClosed else { return }
        if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
        panel.close()
    }
    func windowWillClose(_ notification: Notification) {
        imageView.endDrag(restoreHover: false)
        isClosed = true; exportTask?.cancel(); exportTask = nil; isExporting = false
        savePanel?.cancel(nil); savePanel = nil
        let callback = onClose
        onClose = nil; onRecognize = nil; onOpenSettings = nil; onEdit = nil
        callback?(id)
    }
    func windowDidBecomeKey(_ notification: Notification) { imageView.needsDisplay = true }
    func windowDidResignKey(_ notification: Notification) { imageView.needsDisplay = true }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let recognition = NSMenu()
        recognition.addItem(item("识别文字", action: #selector(recognize)))
        recognition.addItem(item("翻译图片", action: #selector(translate)))
        let recognitionItem = NSMenuItem(title: "识别", action: nil, keyEquivalent: "")
        recognitionItem.submenu = recognition; menu.addItem(recognitionItem)
        menu.addItem(.separator())
        menu.addItem(item("复制当前图像", action: #selector(copyImage), key: "c", modifiers: .command))
        menu.addItem(item("当前图像另存为", action: #selector(saveImage), key: "s", modifiers: .command))
        if onEdit != nil { menu.addItem(item("编辑与标注", action: #selector(editImage))) }
        menu.addItem(.separator())
        let zoom = NSMenu()
        zoom.autoenablesItems = false
        zoom.addItem(item("放大", action: #selector(zoomIn)))
        zoom.addItem(item("缩小", action: #selector(zoomOut)))
        zoom.addItem(item("恢复截图大小", action: #selector(resetSize)))
        zoom.items.forEach { $0.isEnabled = !isLocked }
        let zoomItem = NSMenuItem(title: "显示大小", action: nil, keyEquivalent: "")
        zoomItem.submenu = zoom; menu.addItem(zoomItem)
        let style = NSMenu()
        style.addItem(item("显示边框", action: #selector(toggleBorder), checked: appearance.borderEnabled))
        let borderWidths = NSMenu()
        for width in [1, 2, 3, 4, 6] {
            let choice = item("\(width) px", action: #selector(setBorderWidth(_:)), checked: appearance.borderWidth == Double(width))
            choice.tag = width; borderWidths.addItem(choice)
        }
        let widthItem = NSMenuItem(title: "边框宽度", action: nil, keyEquivalent: "")
        widthItem.submenu = borderWidths; style.addItem(widthItem)
        style.addItem(.separator())
        for value in PinHighlightStyle.allCases {
            let choice = item("选中 · \(value.title)", action: #selector(setHighlightStyle(_:)), checked: appearance.highlightStyle == value)
            choice.representedObject = value.rawValue; style.addItem(choice)
        }
        style.addItem(.separator())
        style.addItem(item("贴图外观设置", action: #selector(openAppearanceSettings)))
        let styleItem = NSMenuItem(title: "贴图外观", action: nil, keyEquivalent: "")
        styleItem.submenu = style; menu.addItem(styleItem)
        menu.addItem(item("窗口阴影", action: #selector(toggleShadow), key: "y", checked: panel.hasShadow))
        menu.addItem(item("窗口置顶", action: #selector(toggleTopmost), key: "t", checked: panel.level == .floating))
        menu.addItem(item("锁定位置", action: #selector(toggleLock), key: "l", checked: isLocked))
        menu.addItem(.separator())
        menu.addItem(item("关闭贴图", action: #selector(close)))
        return menu
    }

    private func item(_ title: String, action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [], checked: Bool? = nil) -> NSMenuItem {
        let result = NSMenuItem(title: title, action: action, keyEquivalent: key)
        result.target = self; result.keyEquivalentModifierMask = modifiers
        if let checked { result.state = checked ? .on : .off }
        return result
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copyImage), #selector(saveImage): return !isClosed && !isExporting
        case #selector(editImage): return !isClosed && !isExporting && onEdit != nil
        default: return true
        }
    }

    @discardableResult func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))])
    }
    @objc func copyImage() {
        guard !isClosed, !isExporting else { return }
        isExporting = true
        Self.latestCopySource = self
        let image = image
        let board = NSPasteboard.general
        let count = board.changeCount
        exportTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let data = await Task.detached(priority: .userInitiated) { ImageExport.encoded(image, jpeg: false) }.value
            guard let self, !Task.isCancelled, !isClosed else { return }
            defer { isExporting = false; exportTask = nil }
            guard Self.latestCopySource === self, board.changeCount == count else { return }
            guard let data else { NSSound.beep(); return }
            board.clearContents()
            if !board.setData(data, forType: .png) { NSSound.beep() }
        }
    }

    func write(to url: URL) throws {
        try Self.write(image, to: url)
    }

    nonisolated private static func write(_ image: CGImage, to url: URL) throws {
        let jpeg = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        guard let data = ImageExport.encoded(image, jpeg: jpeg) else {
            throw NSError(domain: "Inktray.Pin", code: 1, userInfo: [NSLocalizedDescriptionKey: "图片编码失败。"])
        }
        try data.write(to: url, options: .atomic)
    }

    @objc func saveImage() {
        guard !isClosed, !isExporting, panel.attachedSheet == nil else { return }
        imageView.endDrag(restoreHover: false)
        isExporting = true
        let save = NSSavePanel()
        save.allowedContentTypes = ImageExport.supportsJPEG(image) ? [.png, .jpeg] : [.png]
        save.nameFieldStringValue = "InkTray 贴图-\(Int(Date().timeIntervalSince1970)).png"
        save.canCreateDirectories = true
        savePanel = save
        let focus = DialogFocus()
        save.beginSheetModal(for: panel) { [weak self, weak save] response in
            focus.restore()
            guard let self, !self.isClosed else { return }
            let destination = save?.url
            self.savePanel = nil
            guard response == .OK, let destination else {
                self.isExporting = false
                return
            }
            self.exportImage(to: destination)
        }
    }

    private func exportImage(to url: URL) {
        let image = image
        exportTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do { try Self.write(image, to: url); return nil }
                catch { return error.localizedDescription }
            }.value
            guard let self, !Task.isCancelled, !isClosed else { return }
            defer { isExporting = false; exportTask = nil }
            if let failure {
                let focus = DialogFocus()
                let alert = NSAlert(); alert.messageText = "图片保存失败"; alert.informativeText = failure
                alert.beginSheetModal(for: panel) { _ in focus.restore() }
            }
        }
    }
    @objc func editImage() {
        guard !isClosed, !isExporting, let onEdit else { return }
        if onEdit(image) { closeWithoutConfirmation() }
    }
    @objc func recognize() { onRecognize?(image, false) }
    @objc func translate() { onRecognize?(image, true) }
    func applyAppearance(_ value: PinAppearance) {
        appearance = value.normalized
        panel.hasShadow = appearance.shadowEnabled
        panel.invalidateShadow()
        imageView.needsDisplay = true
    }
    @objc func toggleBorder() { var value = appearance; value.borderEnabled.toggle(); applyAppearance(value) }
    @objc func setBorderWidth(_ sender: NSMenuItem) { var value = appearance; value.borderWidth = Double(sender.tag); value.borderEnabled = true; applyAppearance(value) }
    @objc func setHighlightStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = PinHighlightStyle(rawValue: raw) else { return }
        var value = appearance; value.highlightStyle = style; applyAppearance(value)
    }
    @objc func openAppearanceSettings() { onOpenSettings?(panel.screen) }
    @objc func toggleShadow() { var value = appearance; value.shadowEnabled.toggle(); applyAppearance(value) }
    @objc func toggleTopmost() { panel.level = panel.level == .floating ? .normal : .floating }
    @objc func toggleLock() {
        isLocked.toggle()
        imageView.positionLockDidChange()
    }
    @objc func zoomIn() { resize(by: panel.frame.width / originalSize.width * 1.25) }
    @objc func zoomOut() { resize(by: panel.frame.width / originalSize.width / 1.25) }
    @objc func resetSize() { resize(by: 1) }

    @discardableResult
    func zoomByScroll(deltaY: CGFloat, precise: Bool, directionInverted: Bool, anchorInWindow: CGPoint? = nil, requireSelected: Bool = true) -> Bool {
        guard !isClosed, !isLocked, !requireSelected || panel.isKeyWindow else { return false }
        return zoom.scroll(panel, originalSize: originalSize, deltaY: deltaY, precise: precise,
                           directionInverted: directionInverted, anchor: anchorInWindow)
    }

    private func resize(by requested: CGFloat) {
        guard !isLocked else { return }
        zoom.resize(panel, originalSize: originalSize, scale: requested)
    }
}

@MainActor final class PinnedImagePanel: NSPanel {
    weak var pin: PinnedImageController?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    fileprivate func closeFromKeyboard(_ event: NSEvent?) {
        guard isKeyWindow, attachedSheet == nil else { return }
        if let event, event.type == .keyDown, event.isARepeat { return }
        pin?.close()
    }
    override func cancelOperation(_ sender: Any?) { closeFromKeyboard(NSApp.currentEvent) }
    @objc func copy(_ sender: Any?) { pin?.copyImage() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": pin?.copyImage(); return true
            case "s": pin?.saveImage(); return true
            case "w": closeFromKeyboard(event); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor private final class PinnedImageView: NSImageView {
    weak var pin: PinnedImageController?
    private var dragOffset: CGPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        if pin?.isLocked == false {
            addCursorRect(bounds, cursor: dragOffset == nil ? .openHand : .closedHand)
        }
    }

    func positionLockDidChange() {
        if dragOffset != nil { endDrag() }
        else { window?.invalidateCursorRects(for: self) }
    }

    func endDrag(restoreHover: Bool = true) {
        guard dragOffset != nil else { return }
        dragOffset = nil
        window?.invalidateCursorRects(for: self)
        let showsOpenHand = restoreHover && pin?.isLocked == false &&
            window?.frame.contains(NSEvent.mouseLocation) == true
        (showsOpenHand ? NSCursor.openHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        endDrag()
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        guard let window, window.attachedSheet == nil else { return }
        if pin?.isLocked == false {
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            dragOffset = CGPoint(x: pointer.x - window.frame.minX, y: pointer.y - window.frame.minY)
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(self)
        if dragOffset != nil {
            window.invalidateCursorRects(for: self)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragOffset, pin?.isLocked == false else { return }
        // The view and its window move, so follow the pointer in global screen points.
        let pointer = NSEvent.mouseLocation
        window.setFrameOrigin(CGPoint(x: pointer.x - dragOffset.x, y: pointer.y - dragOffset.y))
        // A window move can refresh cursor rects as it crosses a display boundary.
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) { endDrag() }

    override func rightMouseDown(with event: NSEvent) {
        endDrag()
        window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(self)
        if let menu = pin?.makeMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func scrollWheel(with event: NSEvent) {
        guard dragOffset == nil else { return }
        guard let pin, window?.isKeyWindow == true else {
            super.scrollWheel(with: event)
            return
        }
        guard PinnedWindowZoom.isVerticalScroll(event) else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPoint) else { return }
        pin.zoomByScroll(
            deltaY: event.scrollingDeltaY,
            precise: event.hasPreciseScrollingDeltas,
            directionInverted: event.isDirectionInvertedFromDevice,
            anchorInWindow: localPoint
        )
    }
    override func cancelOperation(_ sender: Any?) { window?.cancelOperation(sender) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { (window as? PinnedImagePanel)?.closeFromKeyboard(event); return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "t": pin?.toggleTopmost(); return
            case "y": pin?.toggleShadow(); return
            case "l": pin?.toggleLock(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
        if dragOffset != nil { NSCursor.closedHand.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let appearance = pin?.appearance, let window, let context = NSGraphicsContext.current?.cgContext else { return }
        appearance.drawBorder(in: context, bounds: bounds, scale: window.backingScaleFactor,
                              selected: window.isKeyWindow, includeRegularBorder: true)
    }
}


extension PinAppearance {
    static func color(_ hex: String) -> NSColor {
        let text = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard text.count == 6, let number = UInt32(text, radix: 16) else { return .systemBlue }
        return NSColor(srgbRed: CGFloat((number >> 16) & 255) / 255,
                       green: CGFloat((number >> 8) & 255) / 255,
                       blue: CGFloat(number & 255) / 255, alpha: 1)
    }
    static func hex(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#1684FF" }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
}
