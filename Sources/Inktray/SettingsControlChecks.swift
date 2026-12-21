import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

/// Exercises the actual PreferencesView with a private SQLite store and a network-free catalog.
@MainActor enum SettingsControlChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw Failure("缺少显示器。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = directory.appendingPathComponent("preferences-" + UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalog.self]
        let model = AppModel(storeDirectory: store, client: EngineClient(configuration: configuration), modelCredential: { _ in "" })
        let previousAppearance = NSApp.appearance
        let previousWindow = NSApp.keyWindow
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: min(980, screen.visibleFrame.width - 40),
                                                  height: min(800, screen.visibleFrame.height - 40)),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "InkTray 设置控件验收"
        model.openSettings(.pin)
        window.minSize = CGSize(width: 850, height: 600)
        PreferencesView.install(in: window, model: model)
        window.setContentSize(CGSize(width: min(980, screen.visibleFrame.width - 40), height: min(800, screen.visibleFrame.height - 40)))
        window.center(); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close(); NSApp.appearance = previousAppearance; previousWindow?.makeKeyAndOrderFront(nil) }
        try await settle()
        let probe = try await Probe(window: window)
        var appearances: [[String: Any]] = []
        let themes = [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)]
        for (name, appearance) in themes {
            NSApp.appearance = NSAppearance(named: appearance)
            try await checkCaptureSettings(model, probe, directory: directory, prefix: name)
            model.settings.pinAppearance.highlightStyle = .none
            model.openSettings(.pin)
            try await settle()
            let sidebar = try await checkSidebar(model, probe)
            model.openSettings(.pin)
            try await settle()
            let pin = try await checkPin(model, probe, directory: directory, prefix: name)
            let ocr = try await checkOCR(model, probe, directory: directory, prefix: name)
            model.openSettings(.translation)
            try await settle()
            guard model.settings.translation.mode == .systemTranslation, probe.optionalElement("settings-fetch-models") == nil else {
                throw Failure("系统翻译默认状态或模型配置可见性错误。")
            }
            try await probe.picture().save(to: directory.appendingPathComponent(name + "-translation-system.png"))
            try await probe.click("翻译方式，本地模型")
            try await expect("切换本地翻译") { model.settings.translation.mode == .localService }
            try await settle()
            guard model.status != "设置已保存" else { throw Failure("切换翻译方式后仍误报设置已保存。") }
            _ = try probe.rect("settings-fetch-models")
            model.settings.translation.model = "local-translation"
            try await probe.picture().save(to: directory.appendingPathComponent(name + "-translation-local.png"))
            try await probe.click("翻译方式，系统翻译")
            try await expect("返回系统翻译") { model.settings.translation.mode == .systemTranslation }
            try await settle()
            try await probe.click("settings-save-engine")
            try await settle()
            guard try SettingsStore(directory: store).load().translation == EngineConfig(mode: .systemTranslation, model: "local-translation")
                else { throw Failure("系统翻译未保存或本地模型选择丢失。") }
            appearances.append(["translation": true, "appearance": name, "sidebar": sidebar, "pin": pin, "OCR": ocr, "captureSettings": true])
        }
        // Blurring the settings window changes its keyboard focus chain. Do this
        // after the input tests, using the production window buttons for the capture.
        window.styleMask.insert(.miniaturizable)
        for (index, theme) in themes.enumerated() {
            NSApp.appearance = NSAppearance(named: theme.1)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await settle()
            let titlebarProbe = try await Probe(window: window)
            appearances[index]["titlebar"] = try await checkTitlebar(titlebarProbe, directory: directory, prefix: theme.0)
        }
        window.orderOut(nil)
        let appWindows = try await checkAppWindows(model, store: store, directory: directory, screen: screen)
        let persisted = AppModel(storeDirectory: store, client: EngineClient(configuration: configuration), modelCredential: { _ in "" })
        guard persisted.settings.pinAppearance.highlightStyle == .glow, persisted.settings.ocr.mode == .localService,
              persisted.settings.ocr.model == OfflineCatalog.chosen else { throw Failure("重开隔离设置后没有读到实际选择。") }
        return ["appearances": appearances, "appWindows": appWindows, "persisted": true, "source": "生产设置窗口；自有窗口 SCK；离线 URLProtocol 模型目录",
                "systemReduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion]
    }

    private static func checkCaptureSettings(_ model: AppModel, _ probe: Probe, directory: URL, prefix: String) async throws {
        model.openSettings(.capture)
        try await settle()
        guard !model.settings.smartPrivacyEnabled, !model.settings.captureHistoryEnabled else {
            throw Failure("本机截图隐私选项默认值错误")
        }
        try await probe.click("settings-toggle-智能隐私遮挡")
        try await expect("仅开启隐私遮挡") { model.settings.smartPrivacyEnabled && !model.settings.captureHistoryEnabled }
        try await probe.click("settings-toggle-截图历史")
        try await expect("开启截图历史") { model.settings.captureHistoryEnabled && model.captureHistory.enabled }
        try await settle()
        try await probe.click("保留时间，30 天")
        try await expect("修改保留时间") { model.settings.captureHistoryDays == 30 && model.captureHistory.days == 30 }
        try await settle()
        try await probe.picture().save(to: directory.appendingPathComponent(prefix + "-capture-settings.png"))
        try await probe.click("settings-toggle-截图历史")
        try await expect("关闭截图历史") { !model.settings.captureHistoryEnabled && model.settings.smartPrivacyEnabled }
        try await probe.click("settings-toggle-智能隐私遮挡")
        try await expect("关闭隐私遮挡") { !model.settings.smartPrivacyEnabled }
    }

    private static func checkSidebar(_ model: AppModel, _ probe: Probe) async throws -> [[String: Any]] {
        let window = probe.window
        let originalFrame = window.frame
        defer { window.setFrame(originalFrame, display: true) }

        let toggleID = "settings-sidebar-toggle"
        let activeSection = model.settingsSection
        let rowID = "settings-sidebar-row-" + activeSection.rawValue
        func rowIsVisible() -> Bool {
            guard let row = try? probe.rect(rowID), !row.isEmpty else { return false }
            return window.frame.contains(CGPoint(x: row.midX, y: row.midY))
        }
        func moved(_ before: CGRect, _ after: CGRect) -> Bool {
            abs(before.minX - after.minX) > 0.5 || abs(before.minY - after.minY) > 0.5 ||
                abs(before.width - after.width) > 0.5 || abs(before.height - after.height) > 0.5
        }

        let minimumSize = CGSize(width: 850, height: 600)
        let minimumFrame = CGRect(x: originalFrame.midX - minimumSize.width / 2, y: originalFrame.midY - minimumSize.height / 2,
                                  width: minimumSize.width, height: minimumSize.height)
        var scenarios: [[String: Any]] = []
        for (name, frame) in [("regular", originalFrame), ("minimum", minimumFrame)] {
            window.setFrame(frame, display: true)
            try await settle()
            try await expect("设置侧栏初始可见") { rowIsVisible() }
            let windowFrame = window.frame
            let toggle = try probe.rect(toggleID)
            let point = CGPoint(x: toggle.midX, y: toggle.midY)

            for sidebarShown in [false, true, false, true] {
                try await probe.click(at: point)
                // Sample during the transition as well as after it. Every click uses the same screen point.
                for _ in 0..<5 {
                    if moved(toggle, try probe.rect(toggleID)) || moved(windowFrame, window.frame) {
                        throw Failure("切换设置侧栏时，标题栏按钮或窗口发生了位移。")
                    }
                    try await Task.sleep(for: .milliseconds(55))
                }
                let actionLabel = sidebarShown ? "隐藏设置侧栏" : "显示设置侧栏"
                try await expect("设置侧栏切换") {
                    rowIsVisible() == sidebarShown && probe.optionalElement(actionLabel) != nil
                }
                guard model.settingsSection == activeSection else { throw Failure("切换侧栏改变了当前设置页。") }
            }
            scenarios.append(["case": name, "windowFrame": NSStringFromRect(windowFrame),
                              "toggleFrame": NSStringFromRect(toggle), "clicksAtSamePoint": 4])
        }
        try await settle()
        try await probe.click("settings-sidebar-row-" + SettingsSection.general.rawValue)
        try await expect("侧栏恢复后选择通用设置") { model.settingsSection == .general }
        return scenarios
    }

    private static func checkTitlebar(_ probe: Probe, directory: URL, prefix: String) async throws -> [String: CGFloat] {
        let window = probe.window
        func measure(_ state: String) async throws -> CGFloat {
            let frame = window.frame
            let contentTop = window.convertToScreen(window.contentLayoutRect).maxY
            let toggle = try probe.rect("settings-sidebar-toggle")
            let minX = toggle.maxX + 6
            let maxX = min(frame.minX + 310, frame.maxX - 8)
            let titlebar = CGRect(x: frame.minX, y: contentTop, width: frame.width, height: frame.maxY - contentTop)
            let region = CGRect(x: minX, y: contentTop + 3, width: maxX - minX, height: titlebar.height - 6)
            guard region.width > 0, region.height >= 10 else { throw Failure("无法读取设置窗口标题栏的有效范围。") }
            let picture = try await probe.picture()
            try picture.save(CGRect(x: titlebar.minX, y: titlebar.minY, width: maxX - frame.minX, height: titlebar.height),
                             to: directory.appendingPathComponent(prefix + "-titlebar-" + state + ".png"))
            let stripe = picture.verticalStripeLength(in: region)
            guard stripe < 10 else { throw Failure("设置标题栏出现多余的竖线。\(prefix) \(state)，连续长度 \(stripe) pt。") }
            return stripe
        }

        try await expect("设置窗口为活动窗口") { window.isKeyWindow }
        let active = try await measure("active")
        // Toggle window focus inside this test process without reading another app's surface.
        let focusWindow = NSWindow(contentRect: CGRect(x: window.frame.midX, y: window.frame.minY + 50,
                                                       width: 120, height: 60),
                                   styleMask: .titled, backing: .buffered, defer: false)
        focusWindow.isReleasedWhenClosed = false
        focusWindow.makeKeyAndOrderFront(nil)
        defer { focusWindow.close(); window.makeKeyAndOrderFront(nil) }
        try await expect("设置窗口失去焦点") { focusWindow.isKeyWindow && !window.isKeyWindow }
        try await settle()
        return ["activeStripePt": active, "inactiveStripePt": try await measure("inactive")]
    }

    private static func checkAppWindows(_ model: AppModel, store: URL, directory: URL, screen: NSScreen) async throws -> [[String: Any]] {
        let history = TranslationHistoryStore(directory: store)
        let english = "The lighthouse overlooks a quiet bay. The path follows the coast to the village."
        let chinese = "灯塔俯瞰着宁静的海湾。沿着海岸小径，可以走到村庄。"
        for (source, target) in [(english, chinese), ("The tide returns at dusk.", "潮水在黄昏时归来。")] {
            _ = try history.record(TranslationHistoryEntry(sourceText: source, translatedText: target, sourceLanguage: "en", targetLanguage: "zh-Hans"))
        }
        model.loadTranslationHistory()
        model.sourceLanguage = "en"; model.targetLanguage = "zh-Hans"
        model.sourceText = english; model.translatedText = chinese
        guard model.translationHistory.count == 2,
              let url = SkinResources.url("coast-preview", extension: "jpg"),
              let coast = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw Failure("缺少受控历史记录或项目自有海岸图片。")
        }
        model.settings.captureToolbarSkin = .glass
        var scenes: [[String: Any]] = []
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for narrow in [false, true] {
                let prefix = theme + (narrow ? "-narrow" : "-normal")
                let translation = TranslationWindow(contentRect: CGRect(x: 0, y: 0, width: narrow ? 620 : 740, height: narrow ? 420 : 465),
                    styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                translation.title = "InkTray 翻译验收"; translation.isReleasedWhenClosed = false
                translation.titlebarAppearsTransparent = true; translation.titleVisibility = .hidden
                translation.minSize = CGSize(width: 620, height: 420)
                translation.contentView = NSHostingView(rootView: TranslationView(model: model).tint(AppStyle.accent).ignoresSafeArea())
                translation.setContentSize(CGSize(width: narrow ? 620 : 740, height: narrow ? 420 : 465))
                NSApp.activate(ignoringOtherApps: true)
                translation.center(); translation.makeKeyAndOrderFront(nil)
                try await expect("翻译窗口获得焦点") { translation.isKeyWindow }
                defer { if let sheet = translation.attachedSheet { translation.endSheet(sheet) }; translation.close() }
                try await settle()
                let translated = try await Probe(window: translation)
                for label in ["翻译记录", "复制译文", "原文语言", "译文语言"] {
                    guard translation.frame.contains(try translated.rect(label)) else { throw Failure("翻译控件「\(label)」超出窗口。") }
                }
                try await translated.picture().save(to: directory.appendingPathComponent(prefix + "-translation.png"))
                try await translated.click("翻译记录")
                try await expect("打开翻译历史") { translation.attachedSheet?.isVisible == true }
                try await settle()
                guard let sheet = translation.attachedSheet else { throw Failure("翻译历史表单未出现。") }
                let sheetProbe = try await Probe(window: sheet)
                try await sheetProbe.picture().save(to: directory.appendingPathComponent(prefix + "-history.png"))
                translation.endSheet(sheet); sheet.orderOut(nil); translation.orderOut(nil)

                let doc = ImageDocument(image: coast)
                let editor = NSWindow(contentRect: CGRect(x: 0, y: 0, width: min(screen.visibleFrame.width - 32, narrow ? 900 : 1120),
                                                         height: min(screen.visibleFrame.height - 36, narrow ? 600 : 760)),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                editor.title = "InkTray 图片编辑验收"; editor.isReleasedWhenClosed = false; editor.titlebarAppearsTransparent = true
                editor.minSize = CGSize(width: 900, height: 600)
                editor.contentView = NSHostingView(rootView: EditorView(model: model, document: doc).tint(AppStyle.accent))
                editor.setContentSize(CGSize(width: min(screen.visibleFrame.width - 32, narrow ? 900 : 1120), height: min(screen.visibleFrame.height - 36, narrow ? 600 : 760)))
                editor.center(); editor.makeKeyAndOrderFront(nil)
                defer { editor.close() }
                try await settle()
                let editing = try await Probe(window: editor)
                try await editing.click("画笔")
                try await expect("编辑器选中画笔") { doc.tool == .pen }
                try await settle()
                for label in ["画笔", "识别文字", "复制图片"] {
                    guard editor.frame.contains(try editing.rect(label)) else { throw Failure("编辑控件「\(label)」超出窗口。") }
                }
                try await editing.picture().save(to: directory.appendingPathComponent(prefix + "-editor.png"))
                scenes.append(["case": prefix, "translationWindow": NSStringFromSize(translation.frame.size),
                               "editorWindow": NSStringFromSize(editor.frame.size), "historySheet": NSStringFromSize(sheet.frame.size)])
            }
        }
        return scenes
    }

    private static func checkPin(_ model: AppModel, _ probe: Probe, directory: URL, prefix: String) async throws -> [String: Any] {
        func button(_ item: String) -> String { "选中高亮，" + item }
        let none = try probe.rect(button("无")), glow = try probe.rect(button("柔光"))
        let track = none.union(glow)

        try await probe.click(button("柔光"))
        try await expect("鼠标点击柔光") { model.settings.pinAppearance.highlightStyle == .glow }
        try await settle()
        try await probe.click(button("无"))
        try await expect("鼠标点击无") { model.settings.pinAppearance.highlightStyle == .none }
        try await settle()
        var times = [0.0], names = [prefix + "-switch-0.png"]
        let initial = try await probe.picture()
        var centers = [try initial.thumbCenter(in: track)]
        try initial.save(track.insetBy(dx: -6, dy: -4), to: directory.appendingPathComponent(names[0]))
        let start = ProcessInfo.processInfo.systemUptime
        try await probe.click(button("描边"))
        for deadline in [0.0, 0.045, 0.10, 0.18, 0.32] {
            let delay = start + deadline - ProcessInfo.processInfo.systemUptime
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            let frame = try await probe.picture()
            centers.append(try frame.thumbCenter(in: track))
            let filename = prefix + "-switch-" + String(names.count) + ".png"
            try frame.save(track.insetBy(dx: -6, dy: -4), to: directory.appendingPathComponent(filename))
            times.append(ProcessInfo.processInfo.systemUptime - start); names.append(filename)
        }
        guard model.settings.pinAppearance.highlightStyle == .outline else { throw Failure("点击描边未切换。") }
        let pointerFrame = try await probe.picture()
        let outline = try probe.rect(button("描边"))
        let first = centers[0], last = centers[centers.count - 1], travel = last - first
        guard abs(first - none.midX) <= 4, abs(last - outline.midX) <= 4, travel > track.width * 0.2 else {
            throw Failure("分段滑片起止位置没有对应按钮：\(centers)，目标 \(none.midX)、\(outline.midX)。")
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion && !centers.contains(where: { $0 > first + 2 && $0 < last - 2 }) {
            throw Failure("实拍未检出滑片经过两端之间的位置：\(centers)，时间 \(times)。")
        }
        let pointerBlue = pointerFrame.blueOutline(in: outline)
        let trackBlue = pointerFrame.blueOutline(in: track)
        guard max(pointerBlue, trackBlue) < 0.15 else { throw Failure("鼠标选择后的分段仍有蓝色外框：\(pointerBlue)，\(trackBlue)。") }

        // Move through the production key-view loop. AXSetFocused on a SwiftUI button
        // can change its accessibility focus without assigning a keyboard first responder.
        var reached = false
        for _ in 0..<45 {
            try probe.key(code: 48, characters: "\t")
            try await Task.sleep(for: .milliseconds(40))
            if let target = probe.optionalElement(button("描边")) {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(target, kAXFocusedAttribute as CFString, &value) == .success,
                   value as? Bool == true { reached = true; break }
            }
        }
        guard reached else { throw Failure("Tab 没有进入描边按钮。") }
        try await Task.sleep(for: .milliseconds(75))
        try probe.key(code: 124, characters: "\u{F703}")
        try await expect("键盘右方向键") { model.settings.pinAppearance.highlightStyle == .glow }
        try await settle()
        let focused = try await probe.picture()
        try await probe.click(button("柔光"))
        try await settle()
        let clicked = try await probe.picture()
        try focused.save(track.insetBy(dx: -5, dy: -5), to: directory.appendingPathComponent(prefix + "-keys-track.png"))
        try clicked.save(track.insetBy(dx: -5, dy: -5), to: directory.appendingPathComponent(prefix + "-pointer-track.png"))
        let focusChanged = focused.changedOutline(comparedWith: clicked, in: glow)
        guard focusChanged > 0.015 else { throw Failure("键盘与鼠标在同一按钮上的焦点像素无可见变化：\(focusChanged)。") }
        guard clicked.blueOutline(in: glow) < 0.15 else { throw Failure("鼠标再次点击后外圈仍在。") }
        try clicked.save(to: directory.appendingPathComponent(prefix + "-pin.png"))
        return ["keyboardOutlineChangedFraction": focusChanged, "pointerBlueFraction": pointerBlue,
                "trackBlueFraction": trackBlue, "thumbCenterX": centers, "travelPoints": travel, "animationFrames": names, "sampleTimes": times]
    }

    private static func checkOCR(_ model: AppModel, _ probe: Probe, directory: URL, prefix: String) async throws -> [String: Any] {
        model.settings.ocr = EngineConfig(mode: .systemOCR)
        model.openSettings(.ocr)
        try await settle()
        try await probe.click("识别方式，本地模型")
        try await expect("切换本地识别") { model.settings.ocr.mode == .localService }
        try await settle()
        try await probe.click("识别方式，系统识别")
        try await expect("返回系统识别") { model.settings.ocr.mode == .systemOCR }
        try await settle()
        guard probe.optionalElement("settings-fetch-models") == nil else { throw Failure("系统识别仍显示模型配置。") }
        try await probe.picture().save(to: directory.appendingPathComponent(prefix + "-ocr-system.png"))
        try await probe.click("识别方式，本地模型")
        try await settle()
        try await probe.click("settings-fetch-models")
        try await expect("读取离线模型") { model.modelLists["ocr"]?.contains(OfflineCatalog.chosen) == true && !model.modelLoading.contains("ocr") }
        try await selectModel(in: probe)
        try await expect("原生菜单选择模型") { model.settings.ocr.model == OfflineCatalog.chosen }
        try await probe.click("settings-save-engine")
        try await settle()
        let image = try await probe.picture()
        try image.save(to: directory.appendingPathComponent(prefix + "-ocr-local.png"))
        var frames = [String: CGRect]()
        for key in ["settings-service-address", "settings-model-list", "settings-fetch-models", "settings-save-engine"] {
            frames[key] = try image.visiblePlate(near: probe.rect(key))
        }
        guard let address = frames["settings-service-address"], let picker = frames["settings-model-list"],
              let fetch = frames["settings-fetch-models"], let save = frames["settings-save-engine"],
              abs(address.minX - picker.minX) <= 2, abs(address.maxX - fetch.maxX) <= 2, abs(fetch.maxX - save.maxX) <= 2,
              abs(picker.midY - fetch.midY) <= 1.5,
              [address, picker, fetch, save].allSatisfy({ abs($0.height - 34) <= 2 }) else {
            throw Failure("表单可见底板边界未对齐：\(frames)。")
        }
        return ["selectedModel": model.settings.ocr.model, "visibleFrames": frames.mapValues(NSStringFromRect)]
    }

    private static func selectModel(in probe: Probe) async throws {
        let center = NotificationCenter.default
        var selected = false
        func choose(in menu: NSMenu) -> Bool {
            for (index, item) in menu.items.enumerated() {
                if item.title == OfflineCatalog.chosen {
                    menu.performActionForItem(at: index)
                    return true
                }
                if let submenu = item.submenu, choose(in: submenu) { return true }
            }
            return false
        }
        let observer = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { notice in
            MainActor.assumeIsolated {
                guard let menu = notice.object as? NSMenu else { return }
                let timer = Timer(timeInterval: 0.18, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        selected = choose(in: menu)
                        menu.cancelTracking()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        defer { center.removeObserver(observer) }
        try await probe.click("settings-model-list")
        try await expect("系统模型下拉菜单") { selected }
    }

    private static func settle() async throws { try await Task.sleep(for: .milliseconds(240)) }
    private static func expect(_ stage: String, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure(stage + "未完成。") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    @MainActor final class Probe {
        let window: NSWindow
        let filter: SCContentFilter
        let config = SCStreamConfiguration()

        init(window: NSWindow) async throws {
            self.window = window
            // AppKit can present a child before it appears in WindowServer's shareable list.
            let id = window.windowNumber, pid = ProcessInfo.processInfo.processIdentifier
            guard id > 0 else { throw Failure("验收目标窗口没有有效编号：\(window.title)，id=\(id)。") }
            let deadline = ProcessInfo.processInfo.systemUptime + 1.5
            var owned: SCWindow?
            while window.isVisible && window.windowNumber == id && ProcessInfo.processInfo.systemUptime < deadline {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                owned = content.windows.first { $0.windowID == CGWindowID(id) && $0.owningApplication?.processID == pid }
                if owned != nil { break }
                try await Task.sleep(for: .milliseconds(35))
            }
            guard let owned, window.isVisible, window.windowNumber == id else {
                let parent = window.parent.map { "\($0.title)#\($0.windowNumber)" } ?? "无"
                throw Failure("未取得目标窗口「\(window.title)」，pid=\(pid)，id=\(id)，visible=\(window.isVisible)，parent=\(parent)。")
            }
            filter = SCContentFilter(desktopIndependentWindow: owned)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((filter.contentRect.width * scale).rounded()); config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
        }
        func picture() async throws -> Picture {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return try Picture(image, onScreen: window.frame)
        }
        func optionalElement(_ title: String) -> AXUIElement? {
            window.contentView.flatMap { CaptureSkinChecks.element(title, in: $0) }
        }
        func element(_ title: String) throws -> AXUIElement {
            guard let item = optionalElement(title) else { throw Failure("找不到窗口控件「\(title)」。") }
            return item
        }
        func rect(_ title: String) throws -> CGRect {
            let item = try element(title)
            var origin = CGPoint.zero, size = CGSize.zero
            var rawOrigin: CFTypeRef?, rawSize: CFTypeRef?
            guard let screenTop = NSScreen.screens.first?.frame.maxY,
                  AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &rawOrigin) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &rawSize) == .success,
                  let rawOrigin, let rawSize, CFGetTypeID(rawOrigin) == AXValueGetTypeID(), CFGetTypeID(rawSize) == AXValueGetTypeID(),
                  AXValueGetValue(rawOrigin as! AXValue, .cgPoint, &origin), AXValueGetValue(rawSize as! AXValue, .cgSize, &size) else {
                throw Failure("无法读取 \(title) 的窗口命中范围。")
            }
            return CGRect(x: origin.x, y: screenTop - origin.y - size.height, width: size.width, height: size.height)
        }
        func click(_ label: String) async throws {
            let bounds = try rect(label)
            try await click(at: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        func click(at screenPoint: CGPoint) async throws {
            if !window.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                try await expect("操作窗口获得焦点") { window.isKeyWindow }
            }
            let point = window.convertPoint(fromScreen: screenPoint)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw Failure("无法生成鼠标事件。") }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        func key(code: UInt16, characters: String) throws {
            for type: NSEvent.EventType in [.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: characters,
                                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { throw Failure("无法生成键盘事件。") }
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    struct Picture {
        let image: CGImage, frame: CGRect, scale: CGFloat, rgba: [UInt8]
        init(_ image: CGImage, onScreen frame: CGRect) throws {
            self.image = image; self.frame = frame; scale = CGFloat(image.width) / frame.width
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let base = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure("无法取样窗口像素。") }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            rgba = Array(UnsafeBufferPointer(start: base, count: image.width * image.height * 4))
        }
        func rgb(_ x: CGFloat, _ y: CGFloat) -> (Int, Int, Int) {
            let col = max(0, min(image.width - 1, Int((x - frame.minX) * scale)))
            let row = max(0, min(image.height - 1, Int((frame.maxY - y) * scale)))
            let i = (row * image.width + col) * 4
            return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
        }
        func delta(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
            max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
        }
        func verticalStripeLength(in rect: CGRect) -> CGFloat {
            let step = 1 / scale
            func brightness(at x: CGFloat, _ y: CGFloat) -> Int {
                let (red, green, blue) = rgb(x, y)
                return (red + green + blue) / 3
            }
            var longest: CGFloat = 0
            for x in stride(from: rect.minX, to: rect.maxX, by: step) {
                var length: CGFloat = 0
                for y in stride(from: rect.minY, to: rect.maxY, by: step) {
                    let middle = brightness(at: x, y)
                    let left = middle - brightness(at: x - 2.5, y)
                    let right = middle - brightness(at: x + 2.5, y)
                    // A boundary only differs on one side. Track thin strokes with the
                    // same contrast to both neighbors, regardless of their light/dark tone.
                    if (left >= 8 && right >= 8) || (left <= -8 && right <= -8) {
                        length += step
                        longest = max(longest, length)
                    } else {
                        length = 0
                    }
                }
            }
            return longest
        }

        func thumbCenter(in track: CGRect) throws -> CGFloat {
            // A scanline below the labels crosses the flat face of the pill. The third
            // segment stays empty throughout this first-to-second segment transition.
            let sampleY = track.midY - 9
            let reference = rgb(track.maxX - track.width / 6, sampleY)
            var candidates: [CGFloat] = []
            for x in stride(from: track.minX + 1, to: track.maxX - 2, by: 1 / scale) {
                if delta(rgb(x, sampleY), reference) >= 5 { candidates.append(x) }
            }
            guard candidates.count > Int(track.width * scale * 0.15) else { throw Failure("无法测量分段滑片的实拍位置。") }
            return candidates[candidates.count / 2]
        }
        func blueOutline(in rect: CGRect) -> Double {
            fraction(in: rect) { x, y in
                let (r, g, b) = rgb(x, y)
                return b - r > 35 && b - g > 22
            }
        }
        func changedOutline(comparedWith other: Picture, in rect: CGRect) -> Double {
            fraction(in: rect) { x, y in delta(rgb(x, y), other.rgb(x, y)) > 16 }
        }
        private func fraction(in rect: CGRect, matching: (CGFloat, CGFloat) -> Bool) -> Double {
            let step = 1 / scale, outside = rect.insetBy(dx: -3, dy: -3), inside = rect.insetBy(dx: 5, dy: 5)
            var hits = 0, count = 0
            for y in stride(from: outside.minY, to: outside.maxY, by: step) {
                for x in stride(from: outside.minX, to: outside.maxX, by: step) where !inside.contains(CGPoint(x: x, y: y)) {
                    count += 1; if matching(x, y) { hits += 1 }
                }
            }
            return Double(hits) / Double(max(1, count))
        }
        func visiblePlate(near ax: CGRect) throws -> CGRect {
            // Both controls and the address field use a uniform inset plate. Scan away from
            // the text baseline and use the local row background as the edge reference.
            let step = 1 / scale, y = ax.midY + 9, referenceY = ax.midY + 22
            var x1 = ax.midX, x2 = ax.midX
            func horizontalInk(_ x: CGFloat) -> Bool { delta(rgb(x, y), rgb(x, referenceY)) >= 5 }
            guard horizontalInk(x1) else { throw Failure("无法定位表单底板（AX \(ax)）。") }
            while x1 - step >= frame.minX, horizontalInk(x1 - step) { x1 -= step }
            while x2 + step < frame.maxX, horizontalInk(x2 + step) { x2 += step }
            let x = (x1 + x2) / 2
            var top = ax.midY + 9, bottom = ax.midY - 9
            guard delta(rgb(x, bottom), rgb(x, referenceY)) >= 5 else { throw Failure("无法定位底板下边。") }
            while top < referenceY, delta(rgb(x, top + step), rgb(x, referenceY)) >= 5 { top += step }
            while bottom > ax.midY - 23, delta(rgb(x, bottom - step), rgb(x, referenceY)) >= 5 { bottom -= step }
            return CGRect(x: x1, y: bottom, width: x2 - x1 + step, height: top - bottom + step)
        }
        func save(_ rect: CGRect? = nil, to url: URL) throws {
            let result: CGImage
            if let rect {
                let pixels = CGRect(x: (rect.minX - frame.minX) * scale, y: (frame.maxY - rect.maxY) * scale,
                                    width: rect.width * scale, height: rect.height * scale).integral
                guard let crop = image.cropping(to: pixels) else { throw Failure("无法裁出设置控件。") }
                result = crop
            } else { result = image }
            guard let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else { throw Failure("无法导出设置截图。") }
            try data.write(to: url)
        }
    }

    private final class OfflineCatalog: URLProtocol {
        static let chosen = "local-vision-b"
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, url.path.hasSuffix("/models"), url.host == "127.0.0.1",
                  let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
            }
            client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"local-vision-a"},{"id":"local-vision-b"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
}
