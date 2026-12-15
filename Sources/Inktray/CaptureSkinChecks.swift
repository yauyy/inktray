import AppKit
import ApplicationServices
import CoreMedia
import ScreenCaptureKit
import SwiftUI

/// Exercises toolbar appearance, storage, capture and export with an isolated database.
/// Persisted images use only owned windows. The display-path smoke check compares two known
/// colors inside the owned source window in memory and never writes its display capture.
@MainActor enum CaptureSkinChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        if CommandLine.arguments.contains("--read-persisted-skin-check") {
            let database = directory.deletingLastPathComponent()
            guard directory.lastPathComponent == "readback", database.lastPathComponent.hasPrefix("inktray-skin-check-"),
                  FileManager.default.fileExists(atPath: database.appendingPathComponent("inktray.sqlite3").path) else {
                throw failure("只能重开本次自检创建的设置库。")
            }
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let cold = AppModel(storeDirectory: database, modelCredential: { _ in "" }, textPasteboard: pasteboard)
            try verify(cold.settings, .cat, "新进程重新启动")
            return ["pid": ProcessInfo.processInfo.processIdentifier, "toolbar": cold.settings.captureToolbarSkin.rawValue]
        }
        guard let screen = NSScreen.main else { throw failure("需要一块可用显示器。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("inktray-skin-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: database) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let model = AppModel(storeDirectory: database, modelCredential: { _ in "" }, textPasteboard: pasteboard)
        if CommandLine.arguments.contains("--glass-options-only") {
            return try await verifyGlassOptionControls(model, screen: screen, directory: directory)
        }
        if CommandLine.arguments.contains("--glass-pair-only") {
            return try await verifyGlassToolbarPair(model, screen: screen, directory: directory)
        }
        let store = try SettingsStore(directory: database)
        try verify(model.settings, .system, "新设置")
        let migrations: [([String: String], CaptureSkin)] = [
            ([:], .system), (["captureToolbarSkin": "cat", "captureCursorSkin": "catTuxedo"], .cat),
            (["captureCursorSkin": "glass"], .system), (["captureToolbarSkin": "future"], .system),
            (["captureToolbarSkin": "glass", "captureCursorSkin": "glass"], .glass),
            (["captureToolbarSkin": "catCalico", "captureCursorSkin": "catRagdoll"], .system)
        ]
        for (payload, toolbar) in migrations {
            var json: [String: Any] = payload
            json["appearance"] = "dark"
            json["captureCursor"] = true
            let data = try JSONSerialization.data(withJSONObject: json)
            let legacy = try JSONDecoder().decode(UserSettings.self, from: data)
            try verify(legacy, toolbar, "旧版本数据")
            let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any]
            try require(legacy.appearance == "dark" && legacy.captureCursor && encoded?["captureCursorSkin"] == nil,
                        "加载并保存旧设置后，外观、截图是否包含系统指针或旧光标样式字段不正确。")
        }
        if CommandLine.arguments.contains("--capture-cursor-hotkey") {
            let legacy = Data(#"{"captureToolbarSkin":"cat","captureCursorSkin":"catTuxedo"}"#.utf8)
            model.settings = try JSONDecoder().decode(UserSettings.self, from: legacy)
            model.settings.captureMagnifier = false
            model.settings.captureWindowDetection = false
            return try await CaptureDisplayedCursorChecks().run(model: model, screen: screen, directory: directory)
        }
        let oldAppearance = NSApp.appearance
        defer { NSApp.appearance = oldAppearance }
        let source = PatternWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: 880, height: 540)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false
        source.contentView = PatternView(frame: source.contentRect(forFrameRect: source.frame))
        source.isOpaque = true; source.hasShadow = false
        source.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        source.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        source.center(); NSApp.activate(ignoringOtherApps: true); source.makeKeyAndOrderFront(nil)
        source.displayIfNeeded()
        defer { source.close() }
        let liveWindowPixels = CGPreflightScreenCaptureAccess()
        try await settle()
        let base: CGImage
        if let url = SkinResources.url("coast-preview", extension: "jpg"),
           let photo = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            base = photo
        } else {
            base = try await pixels(of: source, screenCapture: liveWindowPixels)
        }
        model.settings.captureWindowDetection = false
        model.settings.captureMagnifier = false
        var displayProof: [String: Any] = ["tested": false]
        if liveWindowPixels { displayProof = try await verifyDisplayPath(model, source: source, screen: screen) }
        source.orderOut(nil)

        let preferences = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 920, height: min(780, screen.visibleFrame.height - 72)),
                                   styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        preferences.title = "InkTray 皮肤自检"; preferences.isReleasedWhenClosed = false
        model.openSettings(.appearance)
        preferences.titleVisibility = .hidden; preferences.titlebarAppearsTransparent = true
        preferences.toolbarStyle = .unifiedCompact; preferences.titlebarSeparatorStyle = .none
        preferences.minSize = CGSize(width: 850, height: 600)
        preferences.contentViewController = NSHostingController(rootView: PreferencesView(model: model))
        preferences.setContentSize(CGSize(width: 920, height: min(780, screen.visibleFrame.height - 72)))
        preferences.center(); NSApp.activate(ignoringOtherApps: true); preferences.makeKeyAndOrderFront(nil)
        defer { preferences.close() }
        try await settle()
        let glassOnly = CommandLine.arguments.contains("--glass-toolbar-only")
        if !glassOnly {
            try await verifyKeyboard(in: preferences, model: model)
        }
        guard let settingsRoot = preferences.contentView else { throw failure("缺少外观设置内容。") }
        let cards = CaptureSkin.toolbarChoices.compactMap { element("toolbar-skin-choice-" + $0.rawValue, in: settingsRoot) }
        try require(cards.count == 3 && element("鼠标样式", in: settingsRoot) == nil &&
                    element("试用光标", in: settingsRoot) == nil && element("试用点按光标", in: settingsRoot) == nil,
                    "外观页未展示三种操作栏样式，或仍存在光标样式选项。")
        let coordinator = model.prepareCaptureSession(display: ScreenCaptureService.screenID(screen))
        defer { coordinator.cancel() }
        coordinator.startFixture(base)
        guard let view = coordinator.currentSelectionView, let overlay = view.window else { throw failure("截图浮层未就绪。") }
        overlay.title = "InkTray 自检截图浮层"
        let area = CGRect(x: (view.bounds.width * 0.20).rounded(), y: (view.bounds.height * 0.18).rounded(),
                          width: (view.bounds.width * 0.55).rounded(), height: (view.bounds.height * 0.46).rounded())
        view.selection = area; view.onChange?()
        view.document.tool = .rectangle
        let start = CGPoint(x: area.midX - 35, y: area.midY - 22)
        let end = CGPoint(x: area.midX + 35, y: area.midY + 22)
        view.mouseDown(with: try event(.leftMouseDown, at: start, in: view))
        view.mouseDragged(with: try event(.leftMouseDragged, at: end, in: view))
        view.mouseUp(with: try event(.leftMouseUp, at: end, in: view))
        guard let mark = view.document.marks.first?.id, let initial = view.croppedImage() else {
            throw failure("真实浮层未能创建矩形标注或输出选区。")
        }
        let initialPNG = try png(initial)
        var evidence: [String] = []
        var toolbarRenders: [Data] = []
        var expandedRenders: [String: Set<Data>] = [:]
        var glassSurface: [String: [String: Double]] = [:]
        let appearanceModes: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        for toolbar in (glassOnly ? [.glass] : CaptureSkin.toolbarChoices) {
            try await press("操作栏样式，" + toolbar.title, in: settingsRoot)
            try verify(model.settings, toolbar, "设置页")
            try verify(try store.load(), toolbar, "持久化设置")
            try verify(view.settings, toolbar, "进行中的截图")
            try require(view.selection == area && view.document.tool == .rectangle && view.document.marks.map(\.id) == [mark],
                        "切换操作栏样式改变了选区、工具或标注。")
            for (mode, appearance) in appearanceModes {
                NSApp.appearance = NSAppearance(named: appearance)
                preferences.appearance = NSApp.appearance; overlay.appearance = NSApp.appearance
                if toolbar == .glass && mode == "light" {
                    try await CaptureGlassMotionChecks.run(view: view, coordinator: coordinator, directory: directory)
                    evidence += ["glass-tool-motion.gif", "glass-click.gif", "glass-adjacent-click.gif", "glass-motion-frames.json", "glass-selection.json"]
                    evidence += ["glass-scrub.gif", "glass-scrub-white.png", "glass-scrub-color.png", "glass-scrub-black.png"]
                    for item in ["select", "shape", "text", "dark-text"] {
                        evidence += ["glass-\(item)-held.png", "glass-\(item)-rest.png"]
                    }
                    if FileManager.default.fileExists(atPath: directory.appendingPathComponent("glass-text-drag.png").path) {
                        evidence.append("glass-text-drag.png")
                    }
                }
                // Selection handles only appear with the selection tool. Restore the annotation
                // tool after taking each visual sample so subsequent live-switch checks still apply.
                view.document.tool = .select
                view.needsDisplay = true; overlay.displayIfNeeded()
                if toolbar == .glass {
                    // The separate motion film captures the raised lens. This still shows it at rest.
                    try await Task.sleep(for: .milliseconds(760))
                } else { try await settle() }
                let full = try await pixels(of: overlay, screenCapture: liveWindowPixels)
                guard let bar = view.subviews.first(where: { $0.identifier?.rawValue == "capture-toolbar" }),
                      bar.frame.width > 100, !bar.isHidden else { throw failure("主操作栏未显示。") }
                let frame = view.selection.union(bar.frame).insetBy(dx: -46, dy: -48).intersection(view.bounds)
                let name = "overlay-\(toolbar.rawValue)-\(mode).png"
                try png(cropped(full, to: frame, in: view.bounds)).write(to: directory.appendingPathComponent(name))
                evidence.append(name)
                if mode == "light" { toolbarRenders.append(try png(cropped(full, to: bar.frame, in: view.bounds))) }
                if toolbar == .glass {
                    let name = "glass-toolbar-\(mode).png"
                    try png(cropped(full, to: bar.frame.insetBy(dx: -4, dy: -4).intersection(view.bounds), in: view.bounds))
                        .write(to: directory.appendingPathComponent(name))
                    evidence.append(name)
                    glassSurface[mode] = try await verifyGlassSurface(full, bar: bar, view: view, window: overlay,
                                                                      screenCapture: liveWindowPixels)
                }
                if toolbar == .cat || toolbar == .glass {
                    let name = toolbar == .cat ? "settings-\(mode).png" : "settings-glass-\(mode).png"
                    try png(await pixels(of: preferences, screenCapture: liveWindowPixels)).write(to: directory.appendingPathComponent(name))
                    evidence.append(name)
                }
                let expanded = try await expandedToolbars(in: view, window: overlay, captureScreen: liveWindowPixels)
                for (name, data) in expanded {
                    let file = "\(toolbar.rawValue)-\(mode)-\(name).png"
                    try data.write(to: directory.appendingPathComponent(file))
                    evidence.append(file)
                    if mode == "light" { expandedRenders[name, default: []].insert(data) }
                }
                view.document.tool = .rectangle
                guard let crop = view.croppedImage() else { throw failure("截图取证后选区导出失败。") }
                try require(view.selection == area && view.document.marks.map(\.id) == [mark] && (try? png(crop)) == initialPNG,
                            "操作栏切换或取证改变了选区、标注或导出像素。")
            }
        }
        if glassOnly {
            return ["scope": "glass toolbar", "screenCaptureKit": liveWindowPixels, "unifiedGlassSurface": glassSurface, "files": evidence]
        }
        try require(Set(toolbarRenders).count == CaptureSkin.toolbarChoices.count, "主操作栏的三种实际渲染没有差异。")
        let expandedNames: Set<String> = ["pen-options", "side", "radius", "mosaic-options", "pen-pair", "mosaic-pair"]
        try require(Set(expandedRenders.keys) == expandedNames && expandedRenders.values.allSatisfy { $0.count == CaptureSkin.toolbarChoices.count },
                    "不同主题下的二级操作栏渲染相同。")
        let reopened = AppModel(storeDirectory: database, modelCredential: { _ in "" }, textPasteboard: pasteboard)
        try verify(reopened.settings, .cat, "重新打开同一数据库")
        coordinator.cancel()
        let next = reopened.prepareCaptureSession(display: ScreenCaptureService.screenID(screen))
        defer { next.cancel() }
        next.startFixture(base)
        guard let freshView = next.currentSelectionView else { throw failure("重新开始截图失败。") }
        freshView.window?.title = "InkTray 自检工具栏"
        try verify(freshView.settings, .cat, "下一次截图")
        guard let host = freshView.subviews.first(where: { $0.identifier?.rawValue == "capture-toolbar" }),
              let options = freshView.subviews.first(where: { $0.identifier?.rawValue == "capture-options" }) else {
            throw failure("新建截图的主操作栏或属性栏缺失。")
        }
        try await press("画笔", in: host)
        try require(freshView.document.tool == .pen && !options.isHidden, "点按猫咪主栏画笔未显示属性栏。")
        try await press("选择", in: host)
        try require(freshView.document.tool == .select && options.isHidden, "切回选择工具未收起属性栏。")
        next.cancel()
        preferences.orderOut(nil)
        source.level = .normal
        source.setFrame(screen.visibleFrame, display: true)
        source.orderFrontRegardless()
        evidence += try await independentToolbars(model: model, image: base, screen: screen, directory: directory,
                                                  captureScreen: liveWindowPixels)
        let processReadback = try await verifyProcessReload(database: database)
        return ["freshProcessReadback": processReadback, "toolbars": CaptureSkin.toolbarChoices.map(\.rawValue),
                "appearances": appearanceModes.map(\.0), "isolatedDatabaseReload": true, "legacyDecodingCases": migrations.count,
                "removedCursorOptionsAbsent": true, "toolbarPreviews": cards.count,
                "expandedToolbars": expandedRenders.keys.sorted(),
                "unifiedGlassSurface": glassSurface, "annotationAndExportPixelsPreserved": true,
                "source": liveWindowPixels ? "ScreenCaptureKit, owned test window only" : "AppKit, generated test-window fixture",
                "screenCaptureKit": liveWindowPixels, "realDisplayCaptureWithOwnedColorTargets": displayProof,
                "toolbarToolAndOptionsViaAccessibility": true, "captureSession": "production overlay via startFixture with the controlled source",
                "settingsRightArrow": true, "settingsInteraction": "production PreferencesView through accessibility press", "files": evidence]
    }

    private static func independentToolbars(model: AppModel, image: CGImage, screen: NSScreen, directory: URL,
                                            captureScreen: Bool) async throws -> [String] {
        let rect = CGRect(x: screen.frame.midX - 150, y: screen.frame.midY - 95, width: 300, height: 190)
        let region = try CaptureMediaRegion(globalFrame: rect)
        let document = ImageDocument(image: image)
        document.tool = .pen
        let scroll = ScrollCaptureSession(region: region, initialImage: image) { image }
        let recording = RecordingController(region: region, annotationDocument: document)
        let editor = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 920, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        editor.isReleasedWhenClosed = false
        editor.contentView = NSHostingView(rootView: EditorView(model: model, document: document))
        editor.center(); editor.orderFrontRegardless()
        defer { scroll.cancel(); recording.closeForApplicationTermination(); editor.close() }
        scroll.show(); recording.show()
        let windows = NSApp.windows.filter(\.isVisible)
        guard let scrollBar = windows.first(where: { $0.title == "InkTray · 长截图" }),
              let recordBar = windows.first(where: { $0.title == "InkTray 录制" }) else {
            throw failure("长截图或录制准备栏未显示。")
        }
        var evidence: [String] = []
        var variants: [String: Set<Data>] = [:]
        for skin in CaptureSkin.toolbarChoices {
            model.settings.captureToolbarSkin = skin
            scroll.updateToolbarSkin(skin)
            recording.updateToolbarSkin(skin)
            try await settle()
            for (label, window) in [("editor", editor), ("scroll", scrollBar), ("recording", recordBar)] {
                window.displayIfNeeded()
                let image = try await pixels(of: window, screenCapture: captureScreen)
                let sample = try png(image)
                variants[label, default: []].insert(sample)
                let file = "\(skin.rawValue)-\(label).png"
                try sample.write(to: directory.appendingPathComponent(file))
                evidence.append(file)
            }
        }
        try require(variants.values.allSatisfy { $0.count == CaptureSkin.toolbarChoices.count },
                    "图片编辑、长截图或录制窗口打开后没有随操作栏设置切换。")
        recording.closeForApplicationTermination()
        evidence += try await verifyScrollInput(scroll, window: scrollBar, directory: directory, captureScreen: captureScreen)
        return evidence
    }

    /// Send events through the app's normal dispatch path, without moving the
    /// user's pointer or posting input to any other process.
    private static func verifyScrollInput(_ session: ScrollCaptureSession, window: NSWindow,
                                          directory: URL, captureScreen: Bool) async throws -> [String] {
        guard let root = window.contentView else { throw failure("缺少长截图操作栏。") }
        session.updateToolbarSkin(.glass)
        session.setAutomatic(false)
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await settle()
        var evidence: [String] = []
        @discardableResult func snapshot(_ name: String) async throws -> CGImage {
            let file = "scroll-input-" + name + ".png"
            let image = try await pixels(of: window, screenCapture: captureScreen)
            try png(image).write(to: directory.appendingPathComponent(file))
            evidence.append(file)
            return image
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, count: Int = 1) throws {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw failure("无法构造长截图操作栏鼠标事件。")
            }
            NSApp.postEvent(event, atStart: false)
        }
        func key(_ code: UInt16, _ text: String) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
                throw failure("无法构造长截图操作栏键盘事件。")
            }
            NSApp.postEvent(event, atStart: false)
            try await settle()
        }
        guard let axis = element("长截图方向，纵向", in: root),
              AXUIElementSetAttributeValue(axis, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw failure("无法聚焦长截图方向。")
        }
        try await settle()
        try await snapshot("initial")
        try await key(124, "\u{F703}")
        try require(session.axis == .horizontal, "右方向键没有切换到横向。")
        try await snapshot("keyboard")
        try await key(123, "\u{F702}")
        try require(session.axis == .vertical, "左方向键没有切换回纵向。")

        var pending = [root]
        var handle: CaptureDragHandleView?
        while let view = pending.popLast() {
            if let grip = view as? CaptureDragHandleView { handle = grip; break }
            pending.append(contentsOf: view.subviews)
        }
        guard let handle else { throw failure("长截图没有共用拖柄。") }
        let grip = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        let origin = window.frame.origin
        try mouse(.leftMouseDown, grip)
        try mouse(.leftMouseDragged, CGPoint(x: grip.x + 22, y: grip.y - 17))
        try mouse(.leftMouseUp, grip)
        try await settle()
        try require(abs(window.frame.minX - origin.x - 22) <= 1 && abs(window.frame.minY - origin.y + 17) <= 1,
                    "拖柄移动方向或距离错误。")
        try mouse(.leftMouseDown, grip, count: 2)
        try mouse(.leftMouseUp, grip, count: 2)
        try await settle()
        try require(window.frame.origin == origin, "双击长截图拖柄无法归位。")
        let range = try controlCenter("scroll-selection-range", in: root, window: window)
        let initialPreview = session.showPreview
        for expected in [!initialPreview, initialPreview] {
            try mouse(.leftMouseDown, range)
            try mouse(.leftMouseUp, range)
            try await settle()
            try require(session.showPreview == expected, "单击长截图尺寸没有切换拼接预览。")
        }
        for step in [CGFloat(12), -12] {
            let before = session.region.rect
            try mouse(.leftMouseDown, range)
            try mouse(.leftMouseDragged, CGPoint(x: range.x + step, y: range.y - step))
            try mouse(.leftMouseUp, range)
            try await settle()
            try require(session.region.rect == before.offsetBy(dx: step, dy: -step) &&
                        !session.isDraggingSelectionFrame && session.showPreview == initialPreview,
                        "拖动长截图尺寸未正确移动选区，或误切换了预览。")
        }
        try await key(37, "l")
        for _ in 0..<20 where session.phase == .starting { try await settle() }
        try require(session.phase == .capturing, "长截图没有进入采集状态。")
        let copy = try controlCenter("复制长截图并关闭 (⌘C)", in: root, window: window)
        let side = AppStyle.Size.iconButton
        let button = CGRect(x: copy.x - side / 2, y: copy.y - side / 2, width: side, height: side)
        func copyBackground(_ name: String) async throws -> [Double] {
            let image = try await snapshot(name)
            return try glassSurfaceRGB(image, frame: button, bounds: root.bounds)
        }
        let idle = try await copyBackground("collecting")
        try mouse(.mouseMoved, copy, count: 0)
        try await settle()
        let hovered = try await copyBackground("copy-hover")
        try require(rgbDistance(idle, hovered) >= 6, "长截图复制按钮未响应鼠标移入。")
        try mouse(.mouseMoved, CGPoint(x: button.maxX + CaptureChromeLayout.buttonSpacing / 2, y: copy.y), count: 0)
        try await settle()
        let gap = try await copyBackground("gap")
        try require(rgbDistance(idle, gap) <= 3, "长截图按钮间隙残留悬停。")
        try await key(37, "l")
        try require(session.phase == .paused, "长截图未响应暂停快捷键。")
        try await press("继续长截图 (L)", in: root)
        try require(session.phase == .capturing, "长截图未响应继续按钮。")
        return evidence
    }

    /// Measure the actual window composite. Chrome probes run along a strip between the icons
    /// and the rim, discarding the selected lens and occasional glyph by taking the median.
    private static func verifyGlassToolbarPair(_ model: AppModel, screen: NSScreen, directory: URL) async throws -> [String: Any] {
        let originalAppearance = NSApp.appearance
        defer { NSApp.appearance = originalAppearance }
        model.settings.captureToolbarSkin = .glass
        model.settings.captureWindowDetection = false
        model.settings.captureMagnifier = false
        let actualWindow = CGPreflightScreenCaptureAccess()
        let coordinator = model.prepareCaptureSession(display: ScreenCaptureService.screenID(screen))
        defer { coordinator.cancel() }
        let size = screen.frame.size
        let light = CGColor(srgbRed: 0.74, green: 0.82, blue: 0.90, alpha: 1)
        let dark = CGColor(srgbRed: 0.14, green: 0.24, blue: 0.34, alpha: 1)
        func fixture(_ top: CGColor, below: CGColor? = nil, split: CGFloat = 0) throws -> CGImage {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let cg = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("无法生成色块。") }
            cg.setFillColor(top)
            cg.fill(CGRect(origin: .zero, size: size))
            if let below {
                cg.setFillColor(below)
                cg.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height - split))
            }
            guard let image = cg.makeImage() else { throw failure("无法取得色块图像。") }
            return image
        }
        coordinator.startFixture(try fixture(light))
        guard let view = coordinator.currentSelectionView, let window = view.window else { throw failure("缺少截图浮层。") }
        let b = view.bounds
        view.selection = CGRect(x: b.width * 0.15, y: b.height * 0.15, width: b.width * 0.48, height: b.height * 0.32).integral
        view.onChange?()
        try await settle()
        try await press("画笔", in: view)
        try await press("截图圆角", in: view)
        let roles = ["toolbar", "options", "side", "radius"]
        let bars = try roles.map { role -> NSView in
            guard let bar = view.subviews.first(where: { $0.identifier?.rawValue == "capture-" + role }), !bar.isHidden else {
                throw failure("未展开工具栏 " + role)
            }
            return bar
        }
        // At rest both visible plates are 40 pt high. Hosting frames can include extra
        // room for the raised lens and shadow, so measure from their actual centers.
        let main = bars[0].frame, options = bars[1].frame
        let mainBottom = main.midY + 20, optionsTop = options.midY - 20
        let gap = optionsTop - mainBottom, centerOffset = abs(main.midX - options.midX)
        let geometry: [String: Any] = ["mainHost": NSStringFromRect(main), "optionsHost": NSStringFromRect(options),
                                       "horizontalCenterOffsetPt": centerOffset, "visibleGapPt": gap]
        guard options.midY > main.midY else { throw failure("纯色夹具需要将属性栏放在主栏下方。") }
        let split = (mainBottom + optionsTop) / 2
        let fixtures = try [("pale", fixture(light)), ("deep", fixture(dark)), ("split", fixture(light, below: dark, split: split))]
        var failures: [String] = []
        if centerOffset > 1 || abs(gap - 6) > 1 {
            failures.append("主副栏水平中心偏移 \(centerOffset) pt，板间净距 \(gap) pt，预期居中且间隔 6 pt。")
        }
        var cases: [String: Any] = [:]
        let solidAccessibilityStyle = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ||
                                      NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for (appearance, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            window.appearance = NSApp.appearance
            for (scene, image) in fixtures {
                guard view.replaceBackground(image) else { throw failure("纯色背景尺寸不一致。") }
                view.onChange?()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(800))
                let visible = try await pixels(of: window, screenCapture: actualWindow)
                let frames = bars.map(\.frame)
                let region = frames.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -6).intersection(b)
                let key = appearance + "-" + scene
                try png(cropped(visible, to: region, in: b)).write(to: directory.appendingPathComponent(key + ".png"))
                if scene == "pale" {
                    guard let side = bars[2] as? CaptureSideToolbarHost,
                          let index = side.rootView.configuration.visibleSideItems.firstIndex(of: .radius) else {
                        throw failure("未找到截图侧边栏的圆角按钮。")
                    }
                    let y = CaptureChromeLayout.radiusButtonCenterY(side: side.frame, radiusIndex: index,
                        itemCount: side.rootView.configuration.visibleSideItems.count)
                    let plate = CaptureChromeLayout.visibleSideToolbar(side.frame, skin: .glass)
                    let sample = CGRect(x: plate.minX, y: y - plate.width / 2,
                                        width: plate.width, height: plate.width)
                    let selected = try cropped(visible, to: sample, in: b)
                    try await press("截图圆角", in: side)
                    ToolbarHoverTarget.clear(in: side)
                    try require(!view.presentation.isRadiusPopoverPresented, "侧边栏圆角按钮没有取消选中。")
                    // Accessibility activation also animates. Take the resting
                    // reference after the deselection lens has finished fading.
                    try await Task.sleep(for: .milliseconds(650))
                    let inactive = try await pixels(of: window, screenCapture: actualWindow)
                    let unselected = try cropped(inactive, to: sample, in: b)
                    try png(cropped(visible, to: side.frame, in: b)).write(to: directory.appendingPathComponent(appearance + "-side-selected.png"))
                    let resting = try measureSideSelection(selected, unselected, sample: sample)
                    cases[appearance + "-side-selection"] = resting
                    let center = CGPoint(x: sample.midX, y: sample.midY)
                    let up = try event(.leftMouseUp, at: center, in: view)
                    NSApp.postEvent(try event(.leftMouseDown, at: center, in: view), atStart: false)
                    try await settle()
                    let held = try await pixels(of: window, screenCapture: actualWindow)
                    NSApp.postEvent(up, atStart: false)
                    try await settle()
                    try png(cropped(held, to: side.frame, in: b)).write(to: directory.appendingPathComponent(appearance + "-side-pressed.png"))
                    let iconAtRest = sideAccentWidth(selected, sampleWidth: sample.width)
                    let iconWhileHeld = sideAccentWidth(try cropped(held, to: sample, in: b), sampleWidth: sample.width)
                    try require(iconAtRest > 0 && iconWhileHeld > 0, "未能识别侧栏静止或按住的图标。")
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        try require(iconWhileHeld >= iconAtRest + 2, "长按时侧栏玻璃没有放大图标。")
                    }
                    cases[appearance + "-side-press"] = ["restingIconWidthPt": iconAtRest, "raisedIconWidthPt": iconWhileHeld]
                    try require(view.presentation.isRadiusPopoverPresented, "侧边栏圆角按钮没有重新选中。")
                    if actualWindow {
                        try await press("截图圆角", in: side)
                        ToolbarHoverTarget.clear(in: side)
                        try require(!view.presentation.isRadiusPopoverPresented, "快速点击前圆角面板未关闭。")
                        cases[appearance + "-side-click"] = try await verifySideClickMotion(
                            in: view, window: window, sample: sample, restingWidth: resting["widthPt"] ?? CaptureChromeLayout.sideButtonSize,
                            evidence: directory.appendingPathComponent(appearance + "-side-click.gif")
                        )
                        coordinator.onTranslateInPlace = { image in
                            .make(image: image, blocks: [
                                RecognizedTextBlock(normalizedRect: CGRect(x: 0.10, y: 0.14, width: 0.45, height: 0.12),
                                                    text: "Screen capture")
                            ], translatedBlocks: ["屏幕截图"])
                        }
                        cases[appearance + "-side-transfer"] = try await verifySideTransfer(in: view, window: window, side: side,
                            evidence: directory.appendingPathComponent(appearance + "-side-transfer.gif"))
                    }
                }
                bars.forEach { $0.isHidden = true }
                window.displayIfNeeded()
                try await settle()
                let hidden = try await pixels(of: window, screenCapture: actualWindow)
                bars.forEach { $0.isHidden = false }
                let surfaces = try zip(roles, frames).map { try glassSurfaceRGB(visible, vertical: $0 == "side", frame: $1, bounds: b) }
                let backgrounds = try zip(roles, frames).map { try glassSurfaceRGB(hidden, vertical: $0 == "side", frame: $1, bounds: b) }
                cases[key] = ["surfacesRGB": Dictionary(uniqueKeysWithValues: zip(roles, surfaces)),
                              "backgroundRGB": Dictionary(uniqueKeysWithValues: zip(roles, backgrounds))]
                if scene == "split" {
                    let gap = rgbDistance(surfaces[0], surfaces[1])
                    guard rgbDistance(backgrounds[0], backgrounds[1]) >= 60 else { throw failure("明暗分区未覆盖两级栏。") }
                    if gap > 45 || (!solidAccessibilityStyle && gap < 18) {
                        failures.append("\(key) 分区图上的主副栏色差为 \(gap)，超出透色范围。")
                    }
                } else {
                    for i in roles.indices {
                        guard rgbDistance(backgrounds[i], backgrounds[0]) <= 3 else { throw failure("纯色夹具底色不一致。") }
                        if rgbDistance(surfaces[i], surfaces[0]) > 12 || rgbDistance(surfaces[i], backgrounds[i]) < 10 {
                            failures.append("\(key) \(roles[i]) 底色与主栏不一致或与原背景过于接近。")
                        }
                    }
                }
            }
        }
        let report: [String: Any] = ["screenCaptureKit": actualWindow, "geometry": geometry, "samples": cases, "failures": failures]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("glass-pair-pixels.json"))
        try require(failures.isEmpty, failures.joined(separator: " "))
        return report
    }

    /// Record the window continuously so a fresh screenshot request cannot miss a short click.
    private static func recordSideTap(at point: CGPoint, in view: SelectionView, window: NSWindow,
                                      crop: CGRect) async throws -> (movie: GlassEvidenceFrames, down: TimeInterval, up: TimeInterval) {
        let movie = GlassEvidenceFrames()
        let film = try await movie.record(window: window, bounds: view.bounds, crop: crop)
        let clock = CMClockGetHostTimeClock()
        let down: TimeInterval
        let up: TimeInterval
        do {
            try await Task.sleep(for: .milliseconds(250))
            let press = try event(.leftMouseDown, at: point, in: view)
            down = CMClockGetTime(clock).seconds
            NSApp.postEvent(press, atStart: false)
            try await Task.sleep(for: .milliseconds(16))
            let release = try event(.leftMouseUp, at: point, in: view)
            up = CMClockGetTime(clock).seconds
            NSApp.postEvent(release, atStart: false)
            try await Task.sleep(for: .milliseconds(720))
        } catch {
            try? await film.stopCapture()
            throw error
        }
        try await film.stopCapture()
        return (movie, down, up)
    }

    private static func verifySideClickMotion(in view: SelectionView, window: NSWindow, sample: CGRect,
                                              restingWidth: Double, evidence: URL) async throws -> [String: Any] {
        try await Task.sleep(for: .milliseconds(650))
        let beforeClick = try await pixels(of: window, screenCapture: true)
        let baseline = try cropped(beforeClick, to: sample, in: view.bounds)
        let center = CGPoint(x: sample.midX, y: sample.midY)
        let (movie, down, up) = try await recordSideTap(at: center, in: view, window: window, crop: sample)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduced { try movie.save(to: evidence, minimumFrames: 1) }
        try require(view.presentation.isRadiusPopoverPresented, "快速点击没有开启圆角面板。")
        let frames = movie.snapshots()
        // The stream may omit the final static frame. Measure both endpoints using the same still capture.
        window.displayIfNeeded()
        let afterClick = try await pixels(of: window, screenCapture: true)
        let final = try cropped(afterClick, to: sample, in: view.bounds)
        try png(final).write(to: evidence.deletingPathExtension().appendingPathExtension("png"))
        let settled = try measureSideSelection(final, baseline, sample: sample)
        let settledWidth = settled["widthPt"] ?? 0
        try require(abs(settledWidth - restingWidth) <= 1.5,
                    "侧边栏点击后未恢复静止圆形尺寸。点击前 \(restingWidth) pt，松手后已静止 \(settledWidth) pt。")
        var result: [String: Any] = ["frames": frames.count, "inputDurationMs": (up - down) * 1000,
                                     "restingWidthPt": restingWidth, "settledWidthPt": settledWidth, "reduceMotion": reduced]
        if !reduced {
            // The plate expands too. Its edge invalidates any comparison of the
            // whole crop during a press, while the blue ink isolates refraction.
            let restingIcon = sideAccentWidth(final, sampleWidth: sample.width)
            let measured = frames.filter { $0.0 > up + 0.035 && $0.0 < up + 0.28 }.map { _, image in
                sideAccentWidth(image, sampleWidth: sample.width)
            }
            let peak = measured.max() ?? 0
            try require(peak >= restingIcon + 2, "快速点击松开后未出现可见的折射放大。静止图标 \(restingIcon) pt，抬起最大宽度 \(peak) pt。")
            result["restingIconWidthPt"] = restingIcon
            result["raisedIconWidthPt"] = peak
        }
        return result
    }

    // Use the same blue-ink detector for stills and motion. A display's
    // color profile can reduce the green/red difference even on solid ink.
    private static func isSideAccent(_ pixel: NSColor) -> Bool {
        pixel.blueComponent - pixel.redComponent >= 0.33 && pixel.greenComponent - pixel.redComponent >= 0.11
    }

    private static func sideAccentWidth(_ image: CGImage, sampleWidth: CGFloat) -> CGFloat {
        let bitmap = NSBitmapImageRep(cgImage: image)
        let columns = (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return isSideAccent(c)
            }
        }
        guard let first = columns.first, let last = columns.last else { return 0 }
        return CGFloat(last - first + 1) * sampleWidth / CGFloat(bitmap.pixelsWide)
    }

    private static func verifySideTransfer(in view: SelectionView, window: NSWindow, side: CaptureSideToolbarHost,
                                           evidence: URL) async throws -> [String: Any] {
        let items = side.rootView.configuration.visibleSideItems
        guard let ocrIndex = items.firstIndex(of: .ocr), let translationIndex = items.firstIndex(of: .translate) else {
            throw failure("侧栏切换检查缺少文字识别或翻译按钮。")
        }
        let crop = side.frame.insetBy(dx: -4, dy: -5).intersection(view.bounds)
        let ocrY = CaptureChromeLayout.radiusButtonCenterY(side: side.frame, radiusIndex: ocrIndex, itemCount: items.count)
        let translationY = CaptureChromeLayout.radiusButtonCenterY(side: side.frame, radiusIndex: translationIndex, itemCount: items.count)
        let target = CGPoint(x: side.frame.midX, y: translationY)
        let (movie, down, up) = try await recordSideTap(at: target, in: view, window: window, crop: crop)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduced { try movie.save(to: evidence) }
        try require(view.presentation.isTranslationOverlayVisible && !view.presentation.isRadiusPopoverPresented,
                    "从圆角切换到翻译后没有显示译文并收起圆角面板。")

        let frames = movie.snapshots()
        let settled = try cropped(try await pixels(of: window, screenCapture: true), to: crop, in: view.bounds)
        guard let before = frames.last(where: { $0.0 < down })?.1 else {
            throw failure("没有取得侧栏切换前的实拍画面。")
        }
        func blueInk(_ image: CGImage, at y: CGFloat) -> Int {
            let rgb = NSBitmapImageRep(cgImage: image)
            let sx = CGFloat(rgb.pixelsWide) / crop.width, sy = CGFloat(rgb.pixelsHigh) / crop.height
            let rowSpan = (Int((y - 9 - crop.minY) * sy)..<Int((y + 9 - crop.minY) * sy)).clamped(to: 0..<rgb.pixelsHigh)
            let columnSpan = Int((crop.width / 2 - 11) * sx)..<Int((crop.width / 2 + 11) * sx)
            var bluePixels = 0
            for row in rowSpan {
                for col in columnSpan {
                    if let pixel = rgb.colorAt(x: col, y: row)?.usingColorSpace(.sRGB), isSideAccent(pixel) {
                        bluePixels += 1
                    }
                }
            }
            return bluePixels
        }
        func railEdges(_ image: CGImage) throws -> (top: CGFloat, bottom: CGFloat) {
            let rgb = NSBitmapImageRep(cgImage: image)
            let sy = CGFloat(rgb.pixelsHigh) / crop.height
            guard let reference = rgb.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else {
                throw failure("无法读取侧栏底板外的浅色背景。")
            }
            func edge(in rows: [Int]) throws -> CGFloat {
                let center = rgb.pixelsWide / 2
                for row in rows {
                    if let pixel = rgb.colorAt(x: center, y: row)?.usingColorSpace(.sRGB),
                       max(abs(pixel.redComponent - reference.redComponent),
                           abs(pixel.greenComponent - reference.greenComponent),
                           abs(pixel.blueComponent - reference.blueComponent)) > 0.06 {
                        return (CGFloat(row) + 0.5) / sy
                    }
                }
                throw failure("没有找到侧栏底板端点。")
            }
            let cap = Int(24 * sy)
            return try (edge(in: Array(0..<cap)), edge(in: Array((rgb.pixelsHigh - cap..<rgb.pixelsHigh).reversed())))
        }
        let startEdges = try railEdges(before)
        let finalEdges = try railEdges(settled)
        let railTolerance: CGFloat = 1.3
        try require(abs(startEdges.top - finalEdges.top) <= railTolerance &&
                    abs(startEdges.bottom - finalEdges.bottom) <= railTolerance,
                    "侧边栏底板切换完成后没有恢复静止尺寸。")
        var result: [String: Any] = ["frames": frames.count, "reduceMotion": reduced,
                                     "restingRailLengthPt": startEdges.bottom - startEdges.top,
                                     "settledRailLengthPt": finalEdges.bottom - finalEdges.top]
        if !reduced {
            let middleAtRest = max(blueInk(before, at: ocrY), blueInk(settled, at: ocrY))
            let travel = frames.filter { $0.0 > up && $0.0 < up + 0.24 }
            let middleFrames = travel.filter { blueInk($0.1, at: ocrY) >= middleAtRest + 6 }.count
            try require(middleFrames >= 2, "翻译切换时未看到玻璃经过中间的文字识别图标。")
            let expanding = try travel.map { try railEdges($0.1) }
            let topGrowth = expanding.map { startEdges.top - $0.top }.max() ?? 0
            let bottomGrowth = expanding.map { $0.bottom - startEdges.bottom }.max() ?? 0
            try require(min(topGrowth, bottomGrowth) >= 1.4,
                        "侧栏底板切换期间未向两端展开，上端 \(topGrowth) pt，下端 \(bottomGrowth) pt。")
            result["inFlightOCRFrames"] = middleFrames
            result["railTopExpansionPt"] = topGrowth
            result["railBottomExpansionPt"] = bottomGrowth
        }

        try await press("截图圆角", in: side)
        try require(view.presentation.isRadiusPopoverPresented && view.presentation.isTranslationOverlayVisible,
                    "从译文打开圆角时，两个独立选中状态没有同时保留。")
        view.clearTranslationOverlay()
        return result
    }

    /// Measure the visible lens on the same icon with and without selection. The
    /// bounds exclude the column's edge. Its unchanged plate and glyph cancel out.
    private static func measureSideSelection(_ selected: CGImage, _ unselected: CGImage, sample: CGRect) throws -> [String: Double] {
        let on = NSBitmapImageRep(cgImage: selected), off = NSBitmapImageRep(cgImage: unselected)
        let width = on.pixelsWide, height = on.pixelsHigh
        guard width == off.pixelsWide, height == off.pixelsHigh else { throw failure("侧栏选中前后取样尺寸不一致。") }
        var changed = CGRect.null
        var silhouettePixels = 0
        for y in 0..<height {
            var first = width, last = -1
            for x in 0..<width {
                guard let a = on.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let b = off.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { throw failure("无法读取侧栏选中像素。") }
                let delta = max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                                abs(a.blueComponent - b.blueComponent))
                if delta * 255 >= 7 {
                    first = min(first, x)
                    last = x
                }
            }
            // A raised lens can be transparent in the middle. Measure its outer contour.
            if last >= first {
                let span = last - first + 1
                changed = changed.union(CGRect(x: first, y: y, width: span, height: 1))
                silhouettePixels += span
            }
        }
        guard !changed.isNull else { throw failure("侧栏圆角按钮没有可见的选中效果。") }
        let diameterX = changed.width * sample.width / CGFloat(width), diameterY = changed.height * sample.height / CGFloat(height)
        let coverage = CGFloat(silhouettePixels) / (changed.width * changed.height)
        // A disk occupies pi/4 of its bounding box, with small variations at antialiased edges.
        try require(min(diameterX, diameterY) >= 20 && abs(diameterX - diameterY) <= 1.5 && (0.65...0.86).contains(coverage),
                    "侧栏选中轮廓为 \(diameterX) × \(diameterY) pt，像素占比 \(coverage)，预期为正圆。")
        return ["widthPt": diameterX, "heightPt": diameterY, "silhouetteCoverage": coverage]
    }

    static func rgbDistance(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }

    static func glassSurfaceRGB(_ image: CGImage, vertical: Bool = false, frame: CGRect, bounds: CGRect) throws -> [Double] {
        let rect = vertical
            ? CGRect(x: frame.midX - 12, y: frame.minY + frame.height * 0.2, width: 2, height: frame.height * 0.6)
            : CGRect(x: frame.minX + frame.width * 0.2, y: frame.midY - min(13, frame.height / 2 - 4),
                     width: frame.width * 0.6, height: 2)
        let img = NSBitmapImageRep(cgImage: try cropped(image, to: rect, in: bounds))
        var channels = [[Double]](repeating: [], count: 3)
        for y in 0..<img.pixelsHigh {
            for x in 0..<img.pixelsWide {
                guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { throw failure("工具栏取色失败。") }
                for (i, component) in [c.redComponent, c.greenComponent, c.blueComponent].enumerated() {
                    channels[i].append((component * 255).rounded())
                }
            }
        }
        return channels.map { $0.sorted()[$0.count / 2] }
    }

    private static func expandedToolbars(in view: SelectionView, window: NSWindow, captureScreen: Bool) async throws -> [String: Data] {
        guard let main = view.subviews.first(where: { $0.identifier?.rawValue == "capture-toolbar" }),
              let options = view.subviews.first(where: { $0.identifier?.rawValue == "capture-options" }),
              let side = view.subviews.first(where: { $0.identifier?.rawValue == "capture-side" }),
              let radius = view.subviews.first(where: { $0.identifier?.rawValue == "capture-radius" }) else {
            throw failure("缺少选区的标注属性、侧栏或圆角栏。")
        }
        func pair(_ image: CGImage) throws -> Data {
            let rect = main.frame.union(options.frame).insetBy(dx: -16, dy: -12).intersection(view.bounds)
            return try png(cropped(image, to: rect, in: view.bounds))
        }
        try await press("画笔", in: view)
        try await press("截图圆角", in: side)
        defer { view.presentation.isRadiusPopoverPresented = false }
        try require(view.document.tool == .pen && !options.isHidden && !side.isHidden && !radius.isHidden,
                    "点击画笔和截图圆角后没有展开相应操作栏。")
        if view.settings.captureToolbarSkin == .glass { try await Task.sleep(for: .milliseconds(760)) }
        window.displayIfNeeded()
        let full = try await pixels(of: window, screenCapture: captureScreen)
        var result = ["pen-pair": try pair(full)]
        for (name, host) in [("pen-options", options), ("side", side), ("radius", radius)] {
            result[name] = try png(cropped(full, to: host.frame.insetBy(dx: -2, dy: -2), in: view.bounds))
        }
        try await press("涂抹", in: view)
        try require(view.document.tool == .mosaic && !options.isHidden, "涂抹属性栏没有显示。")
        if view.settings.captureToolbarSkin == .glass { try await Task.sleep(for: .milliseconds(760)) }
        window.displayIfNeeded()
        let mosaic = try await pixels(of: window, screenCapture: captureScreen)
        result["mosaic-pair"] = try pair(mosaic)
        result["mosaic-options"] = try png(cropped(mosaic, to: options.frame.insetBy(dx: -2, dy: -2), in: view.bounds))
        return result
    }

    /// Check the old join using a second shot with just the main toolbar hidden.
    /// The two horizontal bands avoid glyphs and run through the corners of split capsules.
    private static func verifyGlassSurface(_ image: CGImage, bar: NSView, view: SelectionView,
                                           window: NSWindow, screenCapture: Bool) async throws -> [String: Double] {
        let lastTool = try CaptureGlassMotionChecks.position(.colorPicker, in: bar, window: window)
        let action = try CaptureGlassMotionChecks.position(.scrollCapture, in: bar, window: window)
        let left = view.convert(lastTool, from: nil), right = view.convert(action, from: nil)
        guard right.x - left.x > 20 else { throw failure("未能定位取色和第一项操作之间的底板。") }
        let probe = CGRect(x: left.x, y: (left.y + right.y) / 2 - 18, width: right.x - left.x, height: 36)
        bar.isHidden = true
        defer { bar.isHidden = false; window.displayIfNeeded() }
        window.displayIfNeeded()
        try await settle()
        let background = try await pixels(of: window, screenCapture: screenCapture)
        let visible = NSBitmapImageRep(cgImage: try cropped(image, to: probe, in: view.bounds))
        let hidden = NSBitmapImageRep(cgImage: try cropped(background, to: probe, in: view.bounds))
        let width = visible.pixelsWide, height = visible.pixelsHigh
        guard width == hidden.pixelsWide, height == hidden.pixelsHigh, width > 10, height > 10 else {
            throw failure("底板与背景的取样尺寸不一致。")
        }
        var changes: [Double] = []
        let band = max(2, height / 8)
        for x in 0..<width {
            var distances: [Double] = []
            for y in Array(0..<band) + Array((height - band)..<height) {
                guard let a = visible.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let b = hidden.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { throw failure("无法读取底板像素。") }
                distances.append(Double(max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                                            abs(a.blueComponent - b.blueComponent))) * 255)
            }
            changes.append(distances.sorted()[distances.count / 2])
        }
        let flank = max(2, width / 8)
        let leftFlank = changes.prefix(flank).sorted()[flank / 2], rightFlank = changes.suffix(flank).sorted()[flank / 2]
        let threshold = max(4, min(leftFlank, rightFlank) * 0.36)
        var gap = 0, widestGap = 0
        for delta in changes {
            gap = delta < threshold ? gap + 1 : 0
            widestGap = max(widestGap, gap)
        }
        let gapPoints = Double(widestGap) / Double(width) * probe.width
        guard min(leftFlank, rightFlank) >= 7, gapPoints < 3 else {
            throw failure("取色与相邻操作之间检测到 \(gapPoints) pt 的底板断开，边侧像素变化为 \(leftFlank)、\(rightFlank)。")
        }
        return ["widestBackgroundGapPt": gapPoints, "leftFlankDeltaRGB": leftFlank, "rightFlankDeltaRGB": rightFlank]
    }

    private static func verifyProcessReload(database: URL) async throws -> [String: Any] {
        guard let binary = Bundle.main.executableURL else { throw failure("无法定位当前签名程序。") }
        let output = database.appendingPathComponent("readback", isDirectory: true)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["--verify-capture-skins", "--read-persisted-skin-check", "--output", output.path]
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        for _ in 0..<100 where child.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        guard !child.isRunning, child.terminationStatus == 0,
              let data = try? Data(contentsOf: output.appendingPathComponent("report.json")),
              let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              result["pid"] as? Int == Int(child.processIdentifier), result["toolbar"] as? String == "cat" else { throw failure("独立复启进程未能读回猫咪操作栏。") }
        return result
    }

    private static func verify(_ settings: UserSettings, _ toolbar: CaptureSkin, _ context: String) throws {
        try require(settings.captureToolbarSkin == toolbar,
                    "\(context) 期望操作栏 \(toolbar.rawValue)，实际 \(settings.captureToolbarSkin.rawValue)。")
    }

    static func controlCenter(_ name: String, in root: NSView, window: NSWindow) throws -> CGPoint {
        guard let element = element(name, in: root),
              let screenTop = NSScreen.screens.first?.frame.maxY else { throw failure("未找到操作栏控件「\(name)」。") }
        var rawPosition: CFTypeRef?, rawSize: CFTypeRef?, origin = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &rawPosition) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &rawSize) == .success,
              let p = rawPosition, let s = rawSize, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0 else {
            throw failure("无法读取「\(name)」的实际命中范围。")
        }
        let location = window.convertPoint(fromScreen: CGPoint(x: origin.x + size.width / 2, y: screenTop - origin.y - size.height / 2))
        guard root.bounds.contains(root.convert(location, from: nil)) else { throw failure("「\(name)」命中范围超出操作栏。") }
        return location
    }

    static func element(_ label: String, in root: NSView) -> AXUIElement? {
        guard let window = root.window else { return nil }
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
        }
        // SwiftUI builds its accessibility children on demand for AX clients. AppKit's local
        // accessibilityChildren() can be empty even while VoiceOver sees every control.
        // Self-process AX actions dispatch synchronously and must stay on the main thread.
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement],
              let owned = windows.first(where: { value($0, kAXTitleAttribute) as? String == window.title }) else { return nil }
        func find(_ node: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 26 else { return nil }
            if [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].contains(where: { value(node, $0) as? String == label }) { return node }
            for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let hit = find(child, depth: depth + 1) { return hit }
            }
            return nil
        }
        return find(owned, depth: 0)
    }

    private static func press(_ label: String, in root: NSView) async throws {
        // Using AppKit's in-process accessibility tree keeps input strictly inside this window.
        for _ in 0..<12 {
            if let button = element(label, in: root), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { try await settle(); return }
            try await Task.sleep(for: .milliseconds(45))
        }
        throw failure("无法点按选项「\(label)」。")
    }

    private static func verifyKeyboard(in window: NSWindow, model: AppModel) async throws {
        guard let root = window.contentView else { throw failure("缺少设置窗口内容。") }
        let label = "操作栏样式，" + CaptureSkin.system.title
        try await press(label, in: root)
        guard let initial = element(label, in: root) else { throw failure("缺少可聚焦的系统操作栏选项。") }
        try require(AXUIElementSetAttributeValue(initial, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, "无法将键盘焦点交给操作栏选项。")
        guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
            isARepeat: false, keyCode: 124) else { throw failure("无法生成右方向键。") }
        window.sendEvent(key)
        try await settle()
        try verify(model.settings, .glass, "操作栏样式右方向键")
        try await press(label, in: root)
    }

    private static func verifyDisplayPath(_ model: AppModel, source: NSWindow, screen: NSScreen) async throws -> [String: Any] {
        let point = CGPoint(x: source.frame.midX - screen.frame.minX, y: screen.frame.maxY - source.frame.midY)
        let rect = CGRect(x: point.x - 35, y: point.y - 10, width: 70, height: 20)
        let screenBounds = CGRect(origin: .zero, size: screen.frame.size)
        func hasMarkerPair(_ pair: [[Int]]) -> Bool {
            pair.count == 2 && pair[0][1] > max(pair[0][0], pair[0][2]) + 25 && pair[1][0] > max(pair[1][1], pair[1][2]) + 25
        }
        let geometry = "screen=\(screen.frame), ownWindow=\(source.frame), ROI=\(rect)"
        var reference: [[Int]] = []
        // Give WindowServer time to actually compose the source onto the target Space before
        // invoking capture. Only the two known points are inspected while waiting.
        for _ in 0..<12 {
            let baseline = try await ScreenCaptureService.capture(screen, showsCursor: false)
            reference = try markerColors(cropped(baseline, to: rect, in: screenBounds))
            if hasMarkerPair(reference) { break }
            source.orderFrontRegardless(); source.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        let ownInfo = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(source.windowNumber)) as? [[String: Any]]
        let onScreen = ownInfo?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
        let layer = ownInfo?.first?[kCGWindowLayer as String] as? Int ?? -1
        try require(hasMarkerPair(reference), "自绘窗口未呈现在目标显示器：RGB=\(reference), onscreen=\(onScreen), layer=\(layer), activeSpace=\(source.isOnActiveSpace), \(geometry)")
        let session = model.prepareCaptureSession(display: ScreenCaptureService.screenID(screen))
        defer { session.cancel() }
        try session.prepare()
        try await session.start()
        guard let view = session.currentSelectionView, view.isImageReady else { throw failure("真实显示器截图未就绪。") }
        view.selection = rect
        guard let crop = view.croppedImage() else { throw failure("真实截图无法输出窗口内的标记。") }
        let result = try markerColors(crop)
        // Window and display SCK paths can apply different SDR output transforms. Match the
        // two hue signatures first, then compare before/after on the same display to within 5/255.
        try require(hasMarkerPair(reference) && hasMarkerPair(result),
                    "真实截图未命中自绘绿/红标记：before=\(reference), after=\(result), \(geometry)")
        try require(zip(reference.flatMap { $0 }, result.flatMap { $0 }).allSatisfy { abs($0 - $1) <= 5 },
                    "真实截图改变了自绘窗口颜色：before=\(reference), after=\(result), \(geometry)")
        return ["tested": true, "beforeRGB": reference, "capturedRGB": result, "geometry": geometry]
    }

    private static func markerColors(_ crop: CGImage) throws -> [[Int]] {
        try [1, 3].map { quarter in
            guard let pixel = crop.cropping(to: CGRect(x: crop.width * quarter / 4, y: crop.height / 2, width: 1, height: 1)) else {
                throw failure("无法读取自检窗口的颜色标记。")
            }
            var rgba = [UInt8](repeating: 0, count: 4)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(data: &rgba, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw failure("无法检查颜色标记。")
            }
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return rgba.prefix(3).map(Int.init)
        }
    }

    private static func event(_ type: NSEvent.EventType, at point: CGPoint, in view: SelectionView) throws -> NSEvent {
        guard let window = view.window, let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw failure("无法创建窗口内鼠标事件。") }
        return event
    }

    private static func pixels(of window: NSWindow, screenCapture: Bool) async throws -> CGImage {
        if screenCapture {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let owned = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) &&
                $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }) else { throw failure("没有找到自检进程的指定窗口。") }
            let filter = SCContentFilter(desktopIndependentWindow: owned)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((filter.contentRect.width * scale).rounded())
            config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw failure("无法取得自检窗口位图。")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let cg = rep.cgImage else { throw failure("无法生成自检窗口像素。") }
        return cg
    }

    private static func cropped(_ image: CGImage, to rect: CGRect, in bounds: CGRect) throws -> CGImage {
        let pixels = rect.applying(CGAffineTransform(scaleX: CGFloat(image.width) / bounds.width, y: CGFloat(image.height) / bounds.height)).integral
        guard let crop = image.cropping(to: pixels) else { throw failure("证据图片裁剪失败。") }
        return crop
    }

    private static func png(_ image: CGImage) throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw failure("PNG 编码失败。") }
        return data
    }

    private static func settle() async throws { try await Task.sleep(for: .milliseconds(160)) }
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.capture-skins", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private final class PatternWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private final class PatternView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSGradient(colors: [NSColor(srgbRed: 0.08, green: 0.28, blue: 0.38, alpha: 1),
                                NSColor(srgbRed: 0.47, green: 0.72, blue: 0.76, alpha: 1),
                                NSColor(srgbRed: 0.90, green: 0.82, blue: 0.72, alpha: 1)])?.draw(in: bounds, angle: 27)
            NSColor.white.withAlphaComponent(0.24).setStroke()
            let grid = NSBezierPath()
            for x in stride(from: 0, through: Int(bounds.maxX), by: 32) { grid.move(to: CGPoint(x: x, y: 0)); grid.line(to: CGPoint(x: x, y: Int(bounds.maxY))) }
            for y in stride(from: 0, through: Int(bounds.maxY), by: 32) { grid.move(to: CGPoint(x: 0, y: y)); grid.line(to: CGPoint(x: Int(bounds.maxX), y: y)) }
            grid.lineWidth = 0.5; grid.stroke()
            for (index, color) in [[30, 164, 100], [218, 65, 98]].enumerated() {
                NSColor(srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255, blue: CGFloat(color[2]) / 255, alpha: 1).setFill()
                NSBezierPath(rect: CGRect(x: bounds.midX - 60 + CGFloat(index * 60), y: bounds.midY - 32, width: 60, height: 64)).fill()
            }
        }
    }
}

extension CaptureSkinChecks {
    private static func verifyGlassOptionControls(_ model: AppModel, screen: NSScreen, directory: URL) async throws -> [String: Any] {
        guard let url = SkinResources.url("coast-preview", extension: "jpg"),
              let background = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw failure("无法载入工具栏验收底图。")
        }
        let oldAppearance = NSApp.appearance
        defer { NSApp.appearance = oldAppearance }
        model.settings.captureToolbarSkin = .glass
        model.settings.captureWindowDetection = false
        model.settings.captureMagnifier = false
        let session = model.prepareCaptureSession(display: ScreenCaptureService.screenID(screen))
        defer { session.cancel() }
        session.startFixture(background)
        guard let view = session.currentSelectionView, let window = view.window else { throw failure("截图浮层未打开。") }
        window.title = "InkTray 二级操作栏验收"
        view.selection = CGRect(x: view.bounds.width * 0.18, y: view.bounds.height * 0.12,
                                width: view.bounds.width * 0.54, height: view.bounds.height * 0.36).integral
        view.onChange?()
        try await settle()
        guard let main = view.subviews.first(where: { $0.identifier?.rawValue == "capture-toolbar" }),
              let options = view.subviews.first(where: { $0.identifier?.rawValue == "capture-options" }) else {
            throw failure("未找到原生窗口内的主副操作栏。")
        }
        let input = try await SettingsControlChecks.Probe(window: window)
        let document = view.document
        var results: [String: Any] = [:]
        func screenRect(_ rect: CGRect) -> CGRect { window.convertToScreen(view.convert(rect, to: nil)) }
        func toolbarsRect() -> CGRect { main.frame.union(options.frame).insetBy(dx: -14, dy: -10).intersection(view.bounds).integral }
        func write(_ name: String, popup: NSWindow? = nil) async throws {
            var roi = screenRect(toolbarsRect())
            if let popup { roi = roi.union(popup.frame.insetBy(dx: -4, dy: -4)) }
            let image = try await RecordingToolbarChecks.pixels(in: roi.intersection(screen.frame).integral, screen: screen,
                                                                windows: [window] + [popup].compactMap { $0 })
            try png(image).write(to: directory.appendingPathComponent(name + ".png"))
        }
        func open(_ label: String) async throws -> NSWindow {
            try await input.click("glass-choice-" + label)
            for _ in 0..<25 {
                if let popup = window.childWindows?.first(where: { $0.title == label && $0.isVisible }) {
                    try require(!popup.frame.intersects(screenRect(main.frame)), "截图下拉菜单遮住了主操作栏。")
                    return popup
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw failure("点击「\(label)」没有展示对应的下拉选项。")
        }
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            window.appearance = NSApp.appearance
            try await press("画笔", in: main)
            try await input.click(NSColor.systemRed.accessibilityName)
            try await Task.sleep(for: .milliseconds(700))
            try require(document.tool == .pen && document.color == .systemRed, "画笔或初始颜色未选中。")
            let red = try input.rect(NSColor.systemRed.accessibilityName), black = try input.rect(NSColor.black.accessibilityName)
            // Between the middle swatches, the static colors and check marks are identical
            // at the two ends of the journey. Only the moving lens changes this sample.
            let travel = [0.30, 0.70].map { fraction in
                CGPoint(x: red.midX + fraction * (black.midX - red.midX), y: red.midY + 5)
            }
            results[mode + "-color"] = try await measureOptionTravel(window: window, bounds: view.bounds, crop: toolbarsRect(),
                screenFrame: screenRect(toolbarsRect()), sampleAt: travel, gif: directory.appendingPathComponent(mode + "-color-switch.gif")) {
                try await input.click(NSColor.black.accessibilityName)
            }
            try require(document.color == .black, "点按最后一个色块没有完成切换。")
            try await write(mode + "-color")
            try await press("文字", in: main)
            let originalBold = document.textBold
            try await input.click("文字粗体")
            try await settle()
            try require(document.tool == .text && document.textBold != originalBold, "点按粗体未改变文字设置。")
            try await write(mode + "-bold")
            try await input.click("文字粗体")
            try await settle()
            try require(document.textBold == originalBold, "第二次点按粗体未复原。")
            try await press("涂抹", in: main)
            let shape = try await open("涂抹方式")
            let shapeInput = try await SettingsControlChecks.Probe(window: shape)
            try await settle()
            try await write(mode + "-shape-list", popup: shape)
            let newShape: ObscureShape = document.obscureShape == .brush ? .rectangle : .brush
            try await shapeInput.click("glass-choice-涂抹方式-" + newShape.title)
            try await Task.sleep(for: .milliseconds(500))
            try require(document.obscureShape == newShape && !shape.isVisible, "鼠标选择涂抹方式后，选项值或收起状态错误。")
            let style = try await open("涂抹效果")
            let styleInput = try await SettingsControlChecks.Probe(window: style)
            let originalStyle = document.obscureStyle
            try styleInput.key(code: 115, characters: "\u{F729}") // Home
            try await Task.sleep(for: .milliseconds(650))
            let middle = try styleInput.rect("glass-choice-涂抹效果-模糊")
            let popupBounds = CGRect(origin: .zero, size: style.frame.size)
            results[mode + "-menu"] = try await measureOptionTravel(window: style, bounds: popupBounds, crop: popupBounds,
                screenFrame: style.frame, sampleAt: [0.25, -0.25].map {
                    CGPoint(x: middle.maxX - 25, y: middle.midY + $0 * middle.height)
                },
                gif: directory.appendingPathComponent(mode + "-menu-switch.gif")) {
                try styleInput.key(code: 119, characters: "\u{F72B}") // End
            }
            try styleInput.key(code: 53, characters: "\u{1B}")
            try await settle()
            try require(!style.isVisible && document.obscureStyle == originalStyle && window.isVisible,
                        "Esc 没有只关闭下拉并保留效果。")
            let choices = try await open("涂抹效果")
            let choiceInput = try await SettingsControlChecks.Probe(window: choices)
            try choiceInput.key(code: 115, characters: "\u{F729}") // Home
            try await settle()
            try choiceInput.key(code: 125, characters: "\u{F701}") // Down
            try await Task.sleep(for: .milliseconds(520))
            try require(choices.isVisible, "方向键导航时菜单提前收起。")
            try await write(mode + "-effect-list", popup: choices)
            try choiceInput.key(code: 36, characters: "\r")
            try await Task.sleep(for: .milliseconds(500))
            try require(document.obscureStyle == .blur && !choices.isVisible && window.isVisible && session.currentSelectionView === view,
                        "Return 没有提交「模糊」或意外完成了截图。")
            // A system blue focus ring paints a continuous band along the top or bottom.
            // Ignore the chevron, glass end caps and the text inside the control.
            let field = try input.rect("glass-choice-涂抹效果")
            let picture = try await input.picture()
            var widestBlueBand = 0.0
            let xs = Array(stride(from: field.minX + 8, through: field.maxX - 8, by: 1))
            for edge in [field.minY, field.maxY] {
                for offset in -3...3 {
                    let blue = xs.filter { x in
                        let (r, g, b) = picture.rgb(x, edge + CGFloat(offset))
                        return b - r > 60 && b - g > 24
                    }
                    widestBlueBand = max(widestBlueBand, Double(blue.count) / Double(max(1, xs.count)))
                }
            }
            try require(widestBlueBand < 0.65, "下拉框收起后仍有连续的蓝色焦点描边。")
            results[mode + "-fieldBlueEdgeCoverage"] = widestBlueBand
            try await write(mode + "-committed")
        }
        results["keyboard"] = "Home, End, Down, Return and Escape delivered through the application event queue"
        results["source"] = "ScreenCaptureKit, production capture overlay and its owned child windows over a fixture image"
        return results
    }

    /// Compare the same physical pixels before, midway through, and after a selection change.
    private static func measureOptionTravel(window: NSWindow, bounds: CGRect, crop: CGRect, screenFrame: CGRect,
                                            sampleAt points: [CGPoint], gif: URL, perform: () async throws -> Void) async throws -> [String: Any] {
        let movie = GlassEvidenceFrames()
        let stream = try await movie.record(window: window, bounds: bounds, crop: crop)
        do {
            try await Task.sleep(for: .milliseconds(200))
            try await perform()
            try await Task.sleep(for: .milliseconds(720))
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
        let samples = movie.snapshots()
        guard let start = samples.first?.1, let finish = samples.last?.1 else {
            throw failure("未取得玻璃选项变化的真实窗口帧。")
        }
        func sample(_ image: CGImage, at center: CGPoint) throws -> [Double] {
            let scale = CGFloat(image.width) / screenFrame.width
            let patch = CGRect(x: (center.x - screenFrame.minX) * scale - 2,
                               y: (screenFrame.maxY - center.y) * scale - 2, width: 5, height: 5).integral
            guard let area = image.cropping(to: patch) else { throw failure("颜色滑片取样点超出窗口。") }
            let rep = NSBitmapImageRep(cgImage: area)
            var channels = [[Double]](repeating: [], count: 3)
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    throw failure("无法读取玻璃滑片的取样点。")
                }
                for (i, value) in [c.redComponent, c.greenComponent, c.blueComponent].enumerated() {
                    channels[i].append(value * 255)
                }
            } }
            return channels.map { $0.sorted()[$0.count / 2] }
        }
        // Two small areas along the path catch different moments of the slide. At 60 Hz a
        // fast-moving lens may intersect an individual point for only one frame.
        let tracks = try points.map { point -> [Double] in
            let a = try sample(start, at: point), b = try sample(finish, at: point)
            return try samples.map { frame in
                let c = try sample(frame.1, at: point)
                return min(rgbDistance(a, c), rgbDistance(b, c))
            }
        }
        let peak = tracks.compactMap { $0.max() }.max() ?? 0
        let firstHit = tracks[0].firstIndex(where: { $0 > 4 })
        let lastHit = tracks[1].lastIndex(where: { $0 > 4 })
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            if !(firstHit.flatMap { first in lastHit.map { first < $0 } } ?? false) {
                let base = gif.deletingPathExtension()
                try png(start).write(to: base.appendingPathExtension("start.png"))
                try png(samples[samples.count / 2].1).write(to: base.appendingPathExtension("middle.png"))
                try png(finish).write(to: base.appendingPathExtension("finish.png"))
                let diagnostic: [String: Any] = ["frame": NSStringFromRect(screenFrame), "samples": points.map { NSStringFromPoint($0) },
                    "movieSize": [start.width, start.height], "deltasRGB": tracks, "frames": samples.count]
                try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys])
                    .write(to: base.appendingPathExtension("json"))
                try movie.save(to: gif, minimumFrames: 1)
                throw failure("\(gif.lastPathComponent) 未测到滑片经过中间选项，\(samples.count) 帧的最大变化 \(peak)/255。")
            }
            try movie.save(to: gif)
        }
        return ["peakInFlightChangeRGB": peak, "frames": samples.count, "reduceMotion": reduceMotion,
                "firstProbeFrame": firstHit ?? -1, "secondProbeFrame": lastHit ?? -1]
    }
}
