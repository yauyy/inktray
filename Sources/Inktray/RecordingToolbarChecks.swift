import AppKit
import ApplicationServices
import AVFoundation
import ScreenCaptureKit
import Vision

@MainActor enum RecordingToolbarChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw failure("缺少测试显示器。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let visible = screen.visibleFrame
        let previous = NSApp.keyWindow
        let originalAppearance = NSApp.appearance
        defer { NSApp.appearance = originalAppearance }
        // A titled, ordinary app window is retained by the production recording filter.
        let fixture = FixtureWindow(contentRect: visible, styleMask: [.titled, .fullSizeContentView],
                               backing: .buffered, defer: false)
        fixture.title = "InkTray 录制验收底图"
        fixture.titlebarAppearsTransparent = true
        fixture.titleVisibility = .hidden
        fixture.isReleasedWhenClosed = false
        fixture.level = .floating
        fixture.hasShadow = false
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            fixture.standardWindowButton(kind)?.isHidden = true
        }
        fixture.contentView = FixtureView(frame: CGRect(origin: .zero, size: visible.size))
        fixture.setFrame(screen.frame, display: true)
        fixture.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { fixture.close(); previous?.makeKeyAndOrderFront(nil) }
        try await settle()
        let center = CGRect(x: visible.midX - visible.width * 0.24, y: visible.midY - visible.height * 0.17,
                            width: visible.width * 0.48, height: visible.height * 0.34).integral
        let edge = CGRect(x: visible.maxX - 150, y: visible.minY + 3, width: 144, height: 88).integral
        var cases: [[String: Any]] = []
        let scenarios: [(String, CGRect, CaptureSkin, NSAppearance.Name)] = [
            ("glass-center", center, .glass, .aqua), ("glass-dark-small-bottom-right", edge, .glass, .darkAqua),
            ("system-center", center, .system, .aqua), ("cat-center", center, .cat, .aqua)
        ]
        let flat = CommandLine.arguments.contains("--glass-pair-only")
        for (name, rect, skin, appearance) in scenarios where skin == .glass || (!flat && !CommandLine.arguments.contains("--glass-options-only")) {
            if flat, let target = fixture.contentView as? FixtureView {
                target.flatColor = NSColor(srgbRed: 0.45, green: 0.56, blue: 0.68, alpha: 1)
                target.needsDisplay = true
                fixture.displayIfNeeded()
            }
            NSApp.appearance = NSAppearance(named: appearance)
            try await settle()
            let result = try await workflow(name: name, rect: rect, skin: skin, screen: screen, fixture: fixture, directory: directory)
            cases.append(result)
        }
        let copyClose: Any = (!flat && !CommandLine.arguments.contains("--glass-options-only"))
            ? try await checkPreviewCopyCloses(rect: center, screen: screen, fixture: fixture)
            : "skipped: glass-only mode"
        return ["cases": cases, "previewCopyCloses": copyClose,
                "capture": "ScreenCaptureKit included owned windows only in evidence; recorded from opaque fixture via RecordingController"]
    }

    private static func workflow(name: String, rect: CGRect, skin: CaptureSkin, screen: NSScreen, fixture: NSWindow,
                                 directory: URL) async throws -> [String: Any] {
        guard fixture.frame.contains(rect) else { throw failure("录制选区超出验收底图。") }
        let region = try CaptureMediaRegion(globalFrame: rect)
        let background = try await pixels(in: rect, screen: screen, windows: [fixture])
        let document = ImageDocument(image: background)
        let checkMask = name == "glass-center"
        if checkMask {
            document.append(ImageMark(tool: .mosaic, points: [CGPoint(x: 18, y: 16), CGPoint(x: 74, y: 40)],
                                      color: .black, width: 10, obscureStyle: .solid))
        }
        var settings = RecordingOptions()
        if name == "glass-dark-small-bottom-right", CommandLine.arguments.contains("--check-gif-preview") {
            settings.format = .gif
        }
        settings.showsCursor = false
        settings.fps = .fps24
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let controller = RecordingController(region: region, annotationDocument: document, options: settings,
                                             toolbarSkin: skin, pasteboard: pasteboard)
        let checkShortcut = checkMask && CommandLine.arguments.contains("--check-clear-shortcut")
        let shortcuts = GlobalShortcuts()
        if checkShortcut {
            controller.shortcuts = shortcuts
            shortcuts.onAction = { [weak controller] action in
                if action == .clearRecordingAnnotations { controller?.clearAnnotations() }
            }
            shortcuts.install()
        }
        defer { controller.closeForApplicationTermination(); shortcuts.stop() }
        if checkShortcut {
            try shortcuts.apply([ShortcutAction.clearRecordingAnnotations.rawValue: .recordingClear])
            guard shortcuts.registeredCount == 0 else { throw failure("准备录制时占用了清屏快捷键。") }
        }
        controller.show()
        var results: [[String: Any]] = []
        var measuredControls: [String: [String: CGFloat]] = [:]
        func window(_ title: String) -> NSWindow? {
            NSApp.windows.compactMap { $0 as? RecordingControlPanel }.first {
                $0.controller === controller && $0.title == title && $0.isVisible
            }
        }
        func documentStage(_ stage: String, title: String = "InkTray 录制", secondary: Bool = false) async throws {
            try await settle()
            guard let main = window(title) else { throw failure("\(stage) 缺少主操作栏「\(title)」。") }
            guard main.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == NSApp.appearance?.name else {
                throw failure("\(stage) 操作栏没有采用目标明暗外观。")
            }
            let extras = window("录制标注选项")
            guard secondary == (extras != nil) else { throw failure("\(stage) 二级栏展示时机错误。") }
            let selection = window("录制预览")?.frame ?? rect
            // Independently measure the glass shell inside the AppKit interaction window.
            let frame = skin == .glass ? main.frame.insetBy(dx: 4.5, dy: 4) : main.frame
            guard skin != .glass || abs(frame.height - 40) <= 1 else { throw failure("\(stage) 单行玻璃底板高度为 \(frame.height) pt。") }
            let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            let toleranceBounds = bounds.insetBy(dx: -1, dy: -1)
            guard toleranceBounds.contains(frame) else { throw failure("\(stage) 主操作栏超出可见边界 \(frame)。") }
            let distance = max(selection.minY - frame.maxY, frame.minY - selection.maxY)
            guard abs(distance - 10) <= 1 else {
                throw failure("\(stage) 主栏到选区应为 10 pt，实测 \(distance)，选区 \(selection)，主栏 \(frame)。")
            }
            let expectedRight = min(max(selection.maxX, bounds.minX + frame.width), bounds.maxX)
            guard abs(expectedRight - frame.maxX) <= 1 else { throw failure("\(stage) 主栏没有对齐选区或按屏边夹取。") }
            var row: [String: Any] = ["stage": stage, "main": NSStringFromRect(frame),
                                      "window": NSStringFromRect(main.frame), "selection": NSStringFromRect(selection), "selectionGap": distance]
            var evidenceRect = main.frame
            if let extras {
                let sub = skin == .glass ? extras.frame.insetBy(dx: 4.5, dy: 4) : extras.frame
                let gap = max(sub.minY - frame.maxY, frame.minY - sub.maxY)
                guard toleranceBounds.contains(sub), !frame.intersects(sub), abs(gap - 6) <= 1 else {
                    throw failure("\(stage) 二级栏与主栏的间距或边界异常：\(gap)，\(sub)。")
                }
                let expected = min(max(frame.midX, bounds.minX + sub.width / 2), bounds.maxX - sub.width / 2)
                guard abs(sub.midX - expected) <= 1 else { throw failure("\(stage) 二级栏没有跟随主栏对齐。") }
                row["options"] = NSStringFromRect(sub); row["optionsGap"] = gap
                evidenceRect = evidenceRect.union(extras.frame)
            }
            let roi = evidenceRect.insetBy(dx: -16, dy: -16).intersection(fixture.frame).integral
            let visibleWindows = NSApp.windows.compactMap { $0 as? RecordingControlPanel }.filter {
                $0.controller === controller && $0.isVisible && roi.intersects($0.frame)
            }
            let file = name + "-" + stage
            let composite = try await pixels(in: roi, screen: screen, windows: [fixture] + visibleWindows)
            let clean = try await pixels(in: roi, screen: screen, windows: [fixture])
            try save(composite, to: directory.appendingPathComponent(file + ".png"))
            try save(clean, to: directory.appendingPathComponent(file + "-background.png"))
            if CommandLine.arguments.contains("--glass-pair-only"), let extras {
                func sample(_ image: CGImage, _ panel: NSWindow) throws -> [Double] {
                    let f = panel.frame
                    let local = CGRect(x: f.minX - roi.minX, y: roi.maxY - f.maxY, width: f.width, height: f.height)
                    return try CaptureSkinChecks.glassSurfaceRGB(image, frame: local,
                                                                 bounds: CGRect(origin: .zero, size: roi.size))
                }
                let primary = try sample(composite, main), secondary = try sample(composite, extras)
                let bg1 = try sample(clean, main), bg2 = try sample(clean, extras)
                let delta = CaptureSkinChecks.rgbDistance
                let colors = ["mainRGB": primary, "optionsRGB": secondary, "mainBackgroundRGB": bg1, "optionsBackgroundRGB": bg2]
                let json = try JSONSerialization.data(withJSONObject: colors, options: [.prettyPrinted, .sortedKeys])
                try json.write(to: directory.appendingPathComponent(file + "-pixels.json"))
                guard delta(bg1, bg2) <= 3, delta(primary, secondary) <= 12,
                      min(delta(primary, bg1), delta(secondary, bg2)) >= 10 else {
                    throw failure("\(file) 两级录制操作栏的底板像素异常，\(colors)。")
                }
            }
            row["evidence"] = file + ".png"
            row["evidenceFrame"] = NSStringFromRect(roi)
            if stage == "mosaic" || stage == "paused" {
                let positions = try controlPositions(paused: stage == "paused", in: main, screenshot: composite, frame: roi)
                measuredControls[stage] = positions
                row["controlX"] = positions
            }
            results.append(row)
        }
        try await documentStage("prepare")
        if checkMask {
            guard let overlay = window("录制标注画布"), overlay.ignoresMouseEvents else {
                throw failure("准备录制时未显示可穿透的遮挡。")
            }
            let ready = try await pixels(in: rect, screen: screen, windows: [fixture, overlay])
            try verifyBlackMask(ready)
            try save(ready, to: directory.appendingPathComponent(name + "-ready-mask.png"))
        }
        guard let primary = window("InkTray 录制") else { throw failure("录制准备栏未出现。") }
        try await press("开始录制", in: primary)
        try await wait("开始录制", controller) { controller.session.state == .recording && !controller.isWorking }
        try await documentStage("recording")
        try click("画笔", in: primary)
        try await wait("展示画笔选项", controller) { document.tool == .pen && window("录制标注选项") != nil }
        guard let options = window("录制标注选项") else { throw failure("画笔选项没有可见窗口。") }
        try await settle()
        try click(NSColor.systemBlue.accessibilityName, in: options)
        try await wait("选中蓝色画笔", controller) { document.color == .systemBlue }
        try await documentStage("pen", secondary: true)
        try click("序号", in: primary)
        try await wait("选中序号", controller) { document.tool == .number }
        try await settle()
        guard let canvas = window("录制标注画布"), !canvas.ignoresMouseEvents else {
            throw failure("序号工具未启用录制标注画布。")
        }
        let center = CGPoint(x: canvas.frame.width / 2, y: canvas.frame.height / 2)
        try click("第一个序号", in: canvas, at: center)
        try await wait("放置序号 1", controller) { document.marks.last?.text == "1" }
        if name == "glass-center", let root = primary.contentView {
            // A toolbar over the active drawing surface must still receive the click.
            let button = try CaptureSkinChecks.controlCenter("清空标注", in: root, window: primary)
            let point = primary.convertPoint(toScreen: button)
            controller.dragToolbar(CGPoint(x: rect.midX - point.x, y: point.y - rect.midY), beginning: true)
            try await settle()
            guard rect.contains(primary.convertPoint(toScreen: button)) else { throw failure("清空按钮未移入录制选区。") }
        }
        try click("清空标注", in: primary)
        try await wait("清空标注并保留序号进度", controller) {
            !document.marks.contains { $0.tool == .number } && document.nextNumber == 2
        }
        if name == "glass-center" {
            controller.resetToolbarPosition()
            try await settle()
        }
        guard document.marks.contains(where: { $0.tool == .mosaic }) == checkMask else {
            throw failure("清空标注改变了已有遮挡。")
        }
        if checkShortcut {
            document.undo()
            guard document.marks.last?.text == "1" else { throw failure("无法撤销第一次清屏。") }
            try await clearByShortcut(controller, directory: directory)
            guard document.nextNumber == 2, document.marks.map(\.tool) == [.mosaic] else {
                throw failure("快捷键清屏后序号或遮挡异常。")
            }
        }
        try click("第二个序号", in: canvas, at: center)
        try await wait("清空后放置序号 2", controller) { document.marks.last?.text == "2" }
        try click("涂抹", in: primary)
        try await wait("切换涂抹工具", controller) { document.tool == .mosaic }
        try await documentStage("mosaic", secondary: true)
        if CommandLine.arguments.contains("--glass-options-only") {
            try await press("glass-choice-涂抹效果", in: options)
            var popup: NSWindow?
            try await wait("打开录制二级效果菜单", controller) {
                popup = options.childWindows?.first { $0.isVisible && $0.title == "涂抹效果" }
                return popup != nil
            }
            guard let popup, screen.visibleFrame.contains(popup.frame) else { throw failure("录制下拉菜单超出屏幕。") }
            try await settle()
            guard !popup.frame.intersects(primary.frame) else { throw failure("录制下拉菜单遮住了主操作栏。") }
            let roi = primary.frame.union(options.frame).union(popup.frame).insetBy(dx: -8, dy: -8).intersection(fixture.frame)
            let image = try await pixels(in: roi, screen: screen, windows: [fixture, primary, options, popup])
            try save(image, to: directory.appendingPathComponent(name + "-effect-options.png"))
            try await press("glass-choice-涂抹效果-模糊", in: popup)
            try await wait("确认录制效果后收起下拉", controller) { document.obscureStyle == .blur && !popup.isVisible }
        }
        try click("暂停录制", in: primary)
        try await wait("录制暂停", controller) { controller.session.state == .paused && !controller.isWorking }
        try await documentStage("paused", secondary: true)
        guard let beforePause = measuredControls["mosaic"], let afterPause = measuredControls["paused"] else {
            throw failure("缺少暂停切换实测位置。")
        }
        let shifts = beforePause.compactMap { key, x in afterPause[key].map { abs(x - $0) } }
        if let largest = shifts.max(), largest > 1 {
            throw failure("暂停时录制控件横移 \(largest) pt，切换前 \(beforePause)，切换后 \(afterPause)。")
        }
        if checkShortcut { try await clearByShortcut(controller, directory: directory) }
        else { try click("清空标注", in: primary) }
        try await wait("暂停期间清空序号", controller) {
            document.nextNumber == 3 && !document.marks.contains { $0.tool == .number }
        }
        try click("继续录制", in: primary)
        try await wait("恢复录制", controller) { controller.session.state == .recording && !controller.isWorking }
        try await press("选择", in: primary)
        try await wait("关闭画笔选项", controller) { document.tool == .select && window("录制标注选项") == nil }
        try await press("结束录制并预览", in: primary)
        try await wait("生成并展示原位预览", controller) {
            controller.session.state == .finished && window("录制预览") != nil && window("录制预览工具栏") != nil
        }
        guard let artifact = controller.session.artifact, let preview = window("录制预览"),
              preview.frame.equalTo(rect), artifact.duration > 0, artifact.frameCount > 0 else {
            throw failure("原位预览位置或生成的录制片段异常。")
        }
        guard shortcuts.registeredCount == 0 else { throw failure("录制结束后仍占用清屏快捷键。") }
        try await documentStage("preview", title: "录制预览工具栏")
        guard let playback = window("录制预览工具栏") else { throw failure("缺少回放控制。") }
        if controller.isPreviewPlaying {
            try await press("暂停播放", in: playback)
            try await wait("暂停回放", controller) { !controller.isPreviewPlaying }
        }
        try await press("播放录制", in: playback)
        try await wait("点击播放", controller) { controller.isPreviewPlaying }
        let first: CGImage
        if artifact.format == .gif {
            guard let source = CGImageSourceCreateWithURL(artifact.url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw failure("无法读取 GIF 首帧。") }
            first = image
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: artifact.url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            first = try await generator.image(at: .zero).image
        }
        guard first.width == Int(region.pixelSize.width + 1) / 2 * 2,
              first.height == Int(region.pixelSize.height + 1) / 2 * 2 else { throw failure("视频解码尺寸与选区不一致。") }
        if checkMask { try verifyBlackMask(first) }
        let error = try colorDifference(background, first)
        guard error < 0.06 else { throw failure("回读视频与自有底图不符，颜色均差 \(error)。") }
        try save(first, to: directory.appendingPathComponent(name + "-decoded-frame.png"))
        let edges = try await checkPreviewBorder(controller, preview: preview, frame: first, toolbar: playback, fixture: fixture,
                                                 screen: screen, directory: directory, name: name)
        if name == "glass-center" {
            let expectedData = try Data(contentsOf: artifact.url)
            controller.copyArtifact()
            try await wait("已贴图复制完成", controller) { !controller.isCopying }
            guard preview.isVisible, controller.isPinned,
                  let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL else {
                throw failure("已贴图录制复制后意外关闭或未写入剪贴板。")
            }
            defer { RecordingClipboard.removeStage(copied) }
            guard try Data(contentsOf: copied) == expectedData else {
                throw failure("已贴图录制复制的文件内容与录制成品不一致。")
            }
        }
        return ["previewEdges": edges, "format": artifact.format.rawValue, "name": name, "states": results, "duration": artifact.duration, "frames": artifact.frameCount,
                "verifiedClearShortcutWithAnotherAppActive": checkShortcut,
                "mouseHitAndNumberAfterClear": "passed: WindowServer hit checks and local mouse events",
                "toolbarSkin": skin.rawValue, "appearance": NSApp.effectiveAppearance.name.rawValue, "positionsBeforePause": beforePause, "positionsAfterPause": afterPause,
                "inheritedMaskVerifiedBeforeStartAndAtFrameZero": checkMask,
                "decodedFixtureRGBError": error, "previewBounds": NSStringFromRect(preview.frame)]
    }

    private static func checkPreviewBorder(_ controller: RecordingController, preview: NSWindow, frame: CGImage, toolbar: NSWindow,
                                           fixture: NSWindow, screen: NSScreen, directory: URL, name: String) async throws -> [String: String] {
        let rect = preview.frame
        var edges: [String: String] = [:]
        var badgeBrightness: [String: CGFloat] = [:]
        func sample(_ stage: String, expected: String? = nil, window: NSWindow? = nil) async throws {
            try await settle()
            let surface = window ?? preview
            guard surface.frame == rect, surface.hasShadow == controller.pinAppearance.shadowEnabled else {
                throw failure("预览尺寸或阴影不符合预期，\(stage)。")
            }
            let image = try await pixels(in: rect, screen: screen, windows: [fixture, surface])
            try save(image, to: directory.appendingPathComponent(name + "-" + stage + ".png"))
            let sampler = CapturePixelSampler(image: image)
            let colors = (0..<8).compactMap { sampler.color(atPixelX: $0, y: image.height / 2) }
            edges[stage] = colors.map(PinAppearance.hex).joined(separator: " ")
            let scale = screen.backingScaleFactor
            badgeBrightness[stage] = sampler.color(atPixelX: image.width - Int(11 * scale), y: Int(18 * scale))?.brightnessComponent
            if let expected {
                let target = PinAppearance.color(expected)
                guard colors.contains(where: {
                    max(abs($0.redComponent - target.redComponent), abs($0.greenComponent - target.greenComponent),
                        abs($0.blueComponent - target.blueComponent)) < 0.035
                }) else { throw failure("录制预览边框颜色异常，\(name) \(stage) 预期 \(expected)。") }
            }
        }
        try await sample("result")
        if controller.toolbarSkin == .system {
            controller.selectionColor = "#57B979"
            try await sample("custom-selection", expected: controller.selectionColor)
        }
        try click("贴到屏幕", in: toolbar)
        try await wait("固定预览", controller) { controller.isPinned && !toolbar.isVisible }
        guard !controller.isPreviewPlaying else { throw failure("固定录制未暂停播放。") }
        try await sample("pinned", expected: controller.pinAppearance.highlightColor)
        var style = PinAppearance()
        style.borderEnabled = true
        style.borderColor = "#FF8800"
        style.borderWidth = 4
        style.highlightColor = "#6633CC"
        style.highlightWidth = 3
        controller.updatePinAppearance(style)
        try await sample("highlighted", expected: style.highlightColor)
        fixture.makeKey()
        try await wait("切换固定窗口焦点", controller) { !controller.isSelectedPin }
        try await sample("inactive", expected: style.borderColor)
        // Compare with a screenshot pin at the exact same screen coordinates and scale.
        let reference = PinnedImageController(image: frame, frame: rect, appearance: style)
        reference.show()
        defer { reference.closeWithoutConfirmation() }
        fixture.makeKey()
        try await sample("image-pin", expected: style.borderColor, window: reference.panel)
        reference.panel.orderOut(nil)
        func borderWidth(_ stage: String) -> Int {
            edges[stage]?.split(separator: " ").prefix { $0 == style.borderColor }.count ?? 0
        }
        guard borderWidth("inactive") == borderWidth("image-pin") else {
            throw failure("录制与截图贴图的边框宽度不同，\(name) \(edges)。")
        }
        style.borderEnabled = false
        style.shadowEnabled = false
        controller.updatePinAppearance(style)
        controller.togglePreviewPlayback()
        try await sample("playing")
        guard edges["playing"]?.contains(style.borderColor) == false, controller.isPreviewPlaying else {
            throw failure("关闭边框后仍有残留或已停止播放。")
        }
        guard let pinned = badgeBrightness["pinned"], let playing = badgeBrightness["playing"], playing - pinned > 0.15 else {
            throw failure("固定图钉未在右上角显示或未在播放时隐藏。")
        }
        return edges
    }

    private static func checkPreviewCopyCloses(rect: CGRect, screen: NSScreen, fixture: NSWindow) async throws -> [String: Any] {
        NSApp.appearance = NSAppearance(named: .aqua)
        try await settle()
        let region = try CaptureMediaRegion(globalFrame: rect)
        let background = try await pixels(in: rect, screen: screen, windows: [fixture])
        let document = ImageDocument(image: background)
        var settings = RecordingOptions()
        settings.showsCursor = false
        settings.fps = .fps24
        let pasteboard = NSPasteboard.withUniqueName()
        let controller = RecordingController(region: region, annotationDocument: document, options: settings,
                                             toolbarSkin: .glass, pasteboard: pasteboard)
        var closed = false
        controller.onClose = { closed = true }
        defer { controller.closeForApplicationTermination(); pasteboard.releaseGlobally() }
        func window(_ title: String) -> NSWindow? {
            NSApp.windows.compactMap { $0 as? RecordingControlPanel }.first {
                $0.controller === controller && $0.title == title && $0.isVisible
            }
        }
        controller.show()
        try await settle()
        guard let primary = window("InkTray 录制") else { throw failure("复制关闭检查缺少录制准备栏。") }
        try await press("开始录制", in: primary)
        try await wait("开始录制以验证复制关闭", controller) { controller.session.state == .recording && !controller.isWorking }
        try await Task.sleep(for: .milliseconds(300))
        try await press("结束录制并预览", in: primary)
        try await wait("生成录制预览以验证复制关闭", controller) {
            controller.session.state == .finished && window("录制预览") != nil && window("录制预览工具栏") != nil
        }
        try await settle()
        guard let artifact = controller.session.artifact,
              let preview = window("录制预览"),
              let playback = window("录制预览工具栏") else {
            throw failure("复制关闭检查缺少录制预览窗口或工具栏。")
        }
        let expected = try Data(contentsOf: artifact.url)
        try click("复制录制并关闭", in: playback)
        try await wait("复制录制后自动关闭预览", controller) { closed && !controller.isCopying }
        guard !preview.isVisible, !playback.isVisible, window("录制预览") == nil, window("录制预览工具栏") == nil else {
            throw failure("复制录制完成后预览窗口或工具栏未关闭。")
        }
        guard !FileManager.default.fileExists(atPath: artifact.url.path) else {
            throw failure("复制关闭后原录制临时文件未清理。")
        }
        guard let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL else {
            throw failure("复制关闭后剪贴板缺少录制文件 URL。")
        }
        defer { RecordingClipboard.removeStage(copied) }
        guard try Data(contentsOf: copied) == expected else {
            throw failure("复制关闭后剪贴板中的录制文件已失效或内容不符。")
        }
        return ["closedOnCopy": true, "pinnedCopyKeepsOpen": true, "copiedBytes": expected.count, "temporaryRemoved": true]
    }

    private static func clearByShortcut(_ controller: RecordingController, directory: URL) async throws {
        guard CGPreflightPostEventAccess(), let binary = Bundle.main.executableURL else {
            throw failure("快捷键实测需要已有的事件投递权限。")
        }
        let helper = Process()
        helper.executableURL = binary
        helper.arguments = ["--capture-appearance-source", "--output", directory.appendingPathComponent(UUID().uuidString).path]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate(); helper.waitUntilExit() }
            NSApp.activate(ignoringOtherApps: true)
        }
        try await wait("辅助程序前置", controller) {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier
        }
        guard helper.isRunning, controller.shortcuts?.recordingClearBinding == .recordingClear else {
            throw failure("默认清屏快捷键未注册。")
        }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(ShortcutBinding.recordingClear.keyCode), keyDown: down)
            event?.flags = [.maskControl, .maskCommand]
            event?.post(tap: .cghidEventTap)
        }
        try await wait("后台快捷键清屏", controller) {
            controller.annotationDocument?.marks.contains { $0.tool == .number } == false
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier else {
            throw failure("快捷键清屏抢走了前台焦点。")
        }
    }

    private static func verifyBlackMask(_ image: CGImage) throws {
        guard let patch = image.cropping(to: CGRect(x: 34, y: 22, width: 24, height: 12)),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw failure("无法读取录制遮挡。") }
        context.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard pixels[3] >= 245, max(pixels[0], pixels[1], pixels[2]) < 24 else {
            throw failure("录制准备画面或首帧未保留截图中的实色遮挡。")
        }
    }

    private static func controlPositions(paused: Bool, in window: NSWindow, screenshot: CGImage,
                                         frame: CGRect) throws -> [String: CGFloat] {
        guard let root = window.contentView else { throw failure("找不到录制状态控件。") }
        var positions: [String: CGFloat] = [:]
        for (key, label) in ["pause": paused ? "继续录制" : "暂停录制", "stop": "结束录制并预览"] {
            guard let element = CaptureSkinChecks.element(label, in: root) else { throw failure("无法定位 \(label)。") }
            var value: CFTypeRef?
            var point = CGPoint.zero
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgPoint, &point) else { throw failure("无法读取 \(key) 的屏幕坐标。") }
            positions[key] = point.x
        }
        guard let pauseX = positions["pause"] else { throw failure("无法定位计时器右侧操作。") }
        // The AX label also contains the red dot or “已暂停”. Measure only the five visible
        // monospaced digits/punctuation on the composited WindowServer screenshot.
        let clockBand = CGRect(x: pauseX - 130, y: window.frame.minY, width: 130, height: window.frame.height).intersection(frame)
        guard clockBand.width > 20, clockBand.height > 0 else { throw failure("计时器取样范围超出屏幕截图。") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        let scale = CGFloat(screenshot.width) / frame.width
        let sampleRect = CGRect(x: (clockBand.minX - frame.minX) * scale, y: (frame.maxY - clockBand.maxY) * scale,
                                width: clockBand.width * scale, height: clockBand.height * scale).integral
        guard let sample = screenshot.cropping(to: sampleRect) else { throw failure("无法裁出计时数字。") }
        try VNImageRequestHandler(cgImage: sample).perform([request])
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first,
                  let range = candidate.string.range(of: "[0-9Oo]{2}[:：][0-9Oo]{2}", options: .regularExpression),
                  let box = try candidate.boundingBox(for: range) else { continue }
            positions["timerDigits"] = frame.minX + (sampleRect.minX + box.boundingBox.minX * CGFloat(sample.width)) / scale
            return positions
        }
        throw failure("无法在实拍操作栏中识别录制计时数字。")
    }

    // AXPress bypasses WindowServer, so it succeeds even if a click would
    // pass through the toolbar. Route events only to our own verified window.
    static func click(_ label: String, in window: NSWindow, at point: CGPoint? = nil) throws {
        guard let root = window.contentView else { throw failure("按钮容器未就绪。") }
        let location = try point ?? CaptureSkinChecks.controlCenter(label, in: root, window: window)
        let screenPoint = window.convertPoint(toScreen: location)
        guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            throw failure("「\(label)」点击位置未命中「\(window.title)」。")
        }
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw failure("无法生成「\(label)」鼠标事件。")
            }
            window.sendEvent(event)
        }
    }

    private static func press(_ label: String, in window: NSWindow) async throws {
        guard let root = window.contentView else { throw failure("按钮容器未就绪。") }
        for _ in 0..<15 {
            if let button = CaptureSkinChecks.element(label, in: root),
               AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { return }
            try await Task.sleep(for: .milliseconds(65))
        }
        throw failure("无法在 \(window.title) 中点按「\(label)」。")
    }

    private static func wait(_ stage: String, _ controller: RecordingController,
                             until done: () -> Bool) async throws {
        let limit = ProcessInfo.processInfo.systemUptime + 12
        while !done() {
            guard controller.session.state != .failed, ProcessInfo.processInfo.systemUptime < limit else {
                throw failure("\(stage) 未完成，状态 \(controller.session.state.rawValue)，\(controller.notice ?? controller.session.error ?? "无附加信息")。")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func settle() async throws { try await Task.sleep(for: .milliseconds(260)) }

    static func pixels(in rect: CGRect, screen: NSScreen, windows: [NSWindow]) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ids = Set(windows.map { CGWindowID($0.windowNumber) })
        let owned = content.windows.filter {
            ids.contains($0.windowID) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        }
        guard owned.count == ids.count, let display = content.displays.first(where: { $0.displayID == ScreenCaptureService.screenID(screen) }) else {
            throw failure("无法从当前显示器取得全部自有验收窗口。")
        }
        let filter = SCContentFilter(display: display, including: owned)
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.ignoreShadowsDisplay = false
        configuration.ignoreGlobalClipDisplay = false
        configuration.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                          width: rect.width, height: rect.height)
        configuration.width = Int((rect.width * screen.backingScaleFactor).rounded())
        configuration.height = Int((rect.height * screen.backingScaleFactor).rounded())
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private static func colorDifference(_ expected: CGImage, _ actual: CGImage) throws -> Double {
        func samples(_ image: CGImage) throws -> [UInt8] {
            guard let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let buffer = context.data else { throw failure("无法对照录制帧。") }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: 1024))
        }
        let source = try samples(expected), decoded = try samples(actual)
        let sum = source.indices.filter { $0 % 4 != 3 }.reduce(0) { $0 + abs(Int(source[$1]) - Int(decoded[$1])) }
        return Double(sum) / (16 * 16 * 3 * 255)
    }

    private static func save(_ image: CGImage, to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw failure("PNG 编码失败。") }
        try data.write(to: url)
    }

    private static func failure(_ message: String) -> RecordingFailure { RecordingFailure(message) }
}

// Filling the entire display fixes the included-windows filter coordinate origin even on a
// display where the menu bar reduces the visible frame. Evidence ROIs stay inside visibleFrame.
private final class FixtureWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class FixtureView: NSView {
    var flatColor: NSColor?
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if let flatColor { flatColor.setFill(); bounds.fill(); return }
        NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.37, blue: 0.49, alpha: 1),
                            NSColor(srgbRed: 0.66, green: 0.77, blue: 0.83, alpha: 1),
                            NSColor(srgbRed: 0.89, green: 0.73, blue: 0.54, alpha: 1)])?.draw(in: bounds, angle: 24)
        NSColor.white.withAlphaComponent(0.22).setFill()
        for x in stride(from: CGFloat(0), to: bounds.width, by: 52) {
            CGRect(x: x, y: 0, width: 2, height: bounds.height).fill()
        }
    }
}
