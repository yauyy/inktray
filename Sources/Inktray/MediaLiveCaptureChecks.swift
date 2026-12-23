import AppKit
import ApplicationServices
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A separate, opt-in real ScreenCaptureKit check. All visible source pixels
/// belong to this process; it never requests microphone access or sends input.
@MainActor enum MediaLiveCaptureChecks {
    static func run(directory parent: URL) async throws -> [String: Any] {
        // Preflight may lag behind SCK. Record it, then verify actual pixels;
        // never reset TCC or call CGRequestScreenCaptureAccess from this check.
        let permissionPreflight = CGPreflightScreenCaptureAccess()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("没有可用显示器。") }
        let directory = parent.appendingPathComponent("live-media-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousKey = NSApp.keyWindow
        // Use an even 16:9 source, wider than the former 1920 px default wherever the display permits.
        let visible = screen.visibleFrame
        let unit = max(1, floor(min(72 / screen.backingScaleFactor, (visible.width - 32) / 32, (visible.height - 64) / 18)))
        let size = CGSize(width: 32 * unit, height: 18 * unit)
        let view = MediaLiveFixtureView(frame: CGRect(origin: .zero, size: size))
        let origin = CGPoint(x: floor(visible.midX - size.width / 2), y: floor(visible.midY - size.height / 2))
        let window = NSWindow(contentRect: CGRect(origin: origin, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
        window.title = "InkTray · 本机媒体检查"; window.isReleasedWhenClosed = false
        window.level = .floating; window.hasShadow = false; window.contentView = view
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let roi = window.convertToScreen(view.convert(view.bounds, to: nil))
        let region = try CaptureMediaRegion(globalFrame: roi)
        let probe = MediaCapturePanel(contentRect: roi.insetBy(dx: roi.width * 0.35, dy: roi.height * 0.35),
                                      styleMask: .borderless, backing: .buffered, defer: false)
        probe.isReleasedWhenClosed = false; probe.isOpaque = true; probe.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        probe.level = NSWindow.Level(rawValue: window.level.rawValue + 2); probe.hasShadow = false
        probe.ignoresMouseEvents = true; probe.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        probe.orderFrontRegardless()
        let animation = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak view] _ in
            Task { @MainActor in view?.step() }
        }
        defer {
            animation.invalidate(); probe.orderOut(nil); probe.close(); window.orderOut(nil); window.close()
            previousKey?.makeKeyAndOrderFront(nil)
        }
        try await Task.sleep(for: .milliseconds(500))
        view.displayIfNeeded()
        let snapshot = try await ScreenCaptureService.capture(region: region, showsCursor: false)
        let snapshotMetrics = try analyze(snapshot)
        try require(snapshot.width == Int(region.pixelSize.width) && snapshot.height == Int(region.pixelSize.height), "真实 ROI 截图像素尺寸不匹配。")
        try assertPixels(snapshotMetrics, label: "真实截图")
        try savePNG(snapshot, to: directory.appendingPathComponent("roi-snapshot.png"))

        var results: [[String: Any]] = []
        for (format, fps) in [(RecordingFormat.mp4, RecordingFrameRate.fps24), (.mp4, .fps30), (.mp4, .fps60), (.gif, .fps30)] {
            let verifyDefaultResolution = format == .mp4 && fps == .fps60
            var options = RecordingOptions(); options.format = format; options.fps = fps
            if !verifyDefaultResolution { options.maxLongEdge = 640 }
            options.showsCursor = false
            let session = RecordingSession(), wallStart = ProcessInfo.processInfo.systemUptime
            var pauseVerified = false, pausedDuration = 0.0
            do {
                try await session.start(region: region, options: options, excludingWindowIDs: ScreenCaptureService.mediaExcludedWindowIDs())
                if format == .mp4 && fps == .fps30 {
                    try await Task.sleep(for: .milliseconds(700))
                    await session.pause()
                    try require(session.state == .paused, "真实录制未进入暂停状态。")
                    try await Task.sleep(for: .milliseconds(100))
                    let before = session.elapsed, pauseStart = ProcessInfo.processInfo.systemUptime
                    try await Task.sleep(for: .milliseconds(500))
                    try require(abs(session.elapsed - before) <= 0.05, "暂停期间录制时长仍在增长。")
                    pausedDuration = ProcessInfo.processInfo.systemUptime - pauseStart + 0.1
                    await session.resume()
                    try require(session.state == .recording, "真实录制未恢复。")
                    try await Task.sleep(for: .milliseconds(650))
                    pauseVerified = true
                } else { try await Task.sleep(for: .milliseconds(1250)) }
                let artifact = try await session.stop()
                try require(artifact.warning == nil, "真实录制提前停止：\(artifact.warning ?? "")")
                try require(artifact.duration > 0.3 && artifact.duration < 4 && artifact.frameCount > 5, "真实录制没有产生有效视频时长。")
                let output = directory.appendingPathComponent("live-\(format.rawValue)-\(fps.rawValue).\(format.fileExtension)")
                try FileManager.default.copyItem(at: artifact.url, to: output)
                let expectedSize = verifyDefaultResolution ? region.pixelSize : try options.encodedPixelSize(for: region.pixelSize)
                var validated = try await validate(url: output, artifact: artifact, expected: expectedSize)
                validated["usedDefaultResolution"] = verifyDefaultResolution
                validated["pauseVerified"] = pauseVerified; validated["pauseWallSeconds"] = pausedDuration
                let wallDuration = ProcessInfo.processInfo.systemUptime - wallStart
                validated["wallSecondsIncludingStartupAndFinalize"] = wallDuration
                if pauseVerified { try require(wallDuration - artifact.duration >= 0.45, "暂停时长仍被计入成片。") }
                results.append(validated)
                try artifact.removeTemporaryFiles()
            } catch {
                await session.cancel()
                throw error
            }
        }
        return ["evidenceDirectory": directory.path, "realScreenCaptureKit": true,
                "permissionPreflight": permissionPreflight,
                "displayCountAvailable": NSScreen.screens.count, "testedDisplayID": region.displayID,
                "testedDisplays": 1, "sourcePixelWidth": region.pixelSize.width, "sourcePixelHeight": region.pixelSize.height,
                "roiSnapshot": snapshotMetrics, "recordings": results,
                "audio": "disabled; no microphone access requested; system/microphone mixing covered separately by generated PCM fixtures",
                "captureRatePolicy": "Encoded timestamps use selected 24/30/60 FPS. Static or slower screen delivery duplicates the latest complete frame; this check does not claim 60 unique desktop frames/second.",
                "scope": "This application's own visible animated window on one display, with a MediaCapturePanel exclusion probe; no generated input or unrelated application content."]
    }

    private static func validate(url: URL, artifact: RecordingArtifact, expected: CGSize) async throws -> [String: Any] {
        let fileSize = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        try require(fileSize > 0, "成片文件为空。")
        let firstImage: CGImage, frameCount: Int, duration: Double
        if artifact.format == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw failure("真实 GIF 无法解码。") }
            firstImage = first; frameCount = CGImageSourceGetCount(source)
            var total = 0.0
            for index in 0..<frameCount {
                guard CGImageSourceCreateImageAtIndex(source, index, nil) != nil else { throw failure("真实 GIF 存在无法解码的帧。") }
                let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
                let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                total += (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] ?? gif?[kCGImagePropertyGIFDelayTime as String]) as? Double ?? 0
            }
            duration = total
            try require(abs(duration - artifact.duration) <= 0.011, "GIF 百分之一秒量化改变了总时长。")
        } else {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw failure("真实 MP4 没有视频轨。") }
            let nominal = try await track.load(.nominalFrameRate), size = try await track.load(.naturalSize)
            try require(abs(Double(nominal) - Double(artifact.fps.rawValue)) < 0.1 && size == expected, "真实 MP4 FPS 或尺寸不匹配。")
            try require(try await asset.loadTracks(withMediaType: .audio).isEmpty, "禁用音源的真实 MP4 包含音轨。")
            duration = try await asset.load(.duration).seconds
            try require(abs(duration - artifact.duration) < 0.08, "真实 MP4 媒体时长与帧时间轴不符。")
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output); try require(reader.startReading(), "真实 MP4 无法开始解码。")
            var count = 0, image: CGImage?
            let context = CIContext(options: [.cacheIntermediates: false])
            while let sample = output.copyNextSampleBuffer() {
                count += sample.numSamples
                if image == nil, let pixel = sample.imageBuffer {
                    image = context.createCGImage(CIImage(cvPixelBuffer: pixel), from: CGRect(origin: .zero, size: expected), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                }
            }
            guard reader.status == .completed, let image else { throw failure("真实 MP4 帧解码未完整完成。") }
            firstImage = image; frameCount = count
        }
        try require(frameCount == artifact.frameCount, "真实成片帧数与编码器报告不一致。")
        try require(firstImage.width == Int(expected.width) && firstImage.height == Int(expected.height), "真实成片像素尺寸不匹配。")
        let metrics = try analyze(firstImage); try assertPixels(metrics, label: artifact.format.title)
        try savePNG(firstImage, to: url.deletingPathExtension().appendingPathExtension("first-frame.png"))
        return ["file": url.path, "bytes": fileSize, "format": artifact.format.rawValue, "selectedFPS": artifact.fps.rawValue,
                "frames": frameCount, "duration": duration, "width": firstImage.width, "height": firstImage.height, "pixels": metrics]
    }
    private static func analyze(_ image: CGImage) throws -> [String: Any] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("不能分析真实捕获像素。") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var teal = 0, magenta = 0
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let red = Int(bytes[index]), green = Int(bytes[index + 1]), blue = Int(bytes[index + 2])
            if red < 65 && green > 90 && green < 190 && blue > 110 && blue < 210 { teal += 1 }
            if red > 200 && green < 65 && blue > 200 { magenta += 1 }
        }
        return ["tealSourceFraction": Double(teal) / Double(width * height), "excludedMagentaFraction": Double(magenta) / Double(width * height)]
    }
    private static func assertPixels(_ metrics: [String: Any], label: String) throws {
        try require((metrics["tealSourceFraction"] as? Double ?? 0) > 0.65, "\(label) 未保留普通自有测试窗口内容。")
        try require((metrics["excludedMagentaFraction"] as? Double ?? 1) < 0.005, "\(label) 录入了应排除的 MediaCapturePanel。")
    }
    private static func savePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure("无法保存真实捕获证据。") }
        CGImageDestinationAddImage(destination, image, nil); try require(CGImageDestinationFinalize(destination), "真实捕获证据封装失败。")
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.media-live-capture", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }

    /// Real ScreenCaptureKit + ScrollCaptureSession verification against an in-process
    /// scrollable window (with sticky header, horizontal scroll, and axis-locked frame drag).
    static func runLiveScroll(directory parent: URL) async throws -> [String: Any] {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("没有可用显示器。") }
        let directory = parent.appendingPathComponent("live-scroll-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousKey = NSApp.keyWindow

        // Leave room to drag the trailing actions over the canvas even on a narrow display.
        let winFrame = CGRect(x: floor(screen.visibleFrame.maxX - 450), y: floor(screen.visibleFrame.midY - 190),
                              width: 420, height: 380)
        let window = NSWindow(contentRect: winFrame, styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
        window.title = "InkTray · 真实长截图检查"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSView(frame: CGRect(origin: .zero, size: winFrame.size))
        let headerHeight: CGFloat = 34
        let header = StickyHeaderView(frame: CGRect(x: 0, y: winFrame.height - headerHeight, width: winFrame.width, height: headerHeight))
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: winFrame.width, height: winFrame.height - headerHeight))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let docView = LiveScrollDocumentView(frame: CGRect(x: 0, y: 0, width: 420, height: 1280), horizontal: false)
        scroll.documentView = docView
        root.addSubview(scroll)
        root.addSubview(header)
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.displayIfNeeded()
        defer {
            window.orderOut(nil); window.close()
            previousKey?.makeKeyAndOrderFront(nil)
        }

        // Start scrolled to top (flipped-style top in AppKit NSScrollView).
        func scrollTo(x: CGFloat, topY: CGFloat) {
            let docHeight = scroll.documentView?.bounds.height ?? docView.bounds.height
            let maxY = max(0, docHeight - scroll.contentView.bounds.height)
            let targetY = max(0, maxY - topY)
            let proposed = NSRect(origin: CGPoint(x: x, y: targetY), size: scroll.contentView.bounds.size)
            let clamped = scroll.contentView.constrainBoundsRect(proposed)
            scroll.contentView.scroll(to: clamped.origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
        }
        scrollTo(x: 0, topY: 0)
        try await Task.sleep(for: .milliseconds(350))

        // 1. Vertical real SCK capture including sticky header + live scrollbar + UI overlay exclusion.
        let verticalROI = window.convertToScreen(root.convert(root.bounds, to: nil))
        let verticalRegion = try CaptureMediaRegion(globalFrame: verticalROI)
        let initialV = try await ScreenCaptureService.capture(region: verticalRegion)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let vSession = ScrollCaptureSession(region: verticalRegion, document: ImageDocument(image: initialV), defaultAxis: .vertical, toolbarSkin: .glass,
                                            pasteboard: clipboard) { r in
            try await ScreenCaptureService.capture(region: r)
        }
        var verticalResult: CGImage?
        vSession.onFinish = { verticalResult = $0 }
        vSession.show()
        vSession.start()
        try await wait("live vertical start") { vSession.phase == .capturing && !vSession.isBusy }
        for topY: CGFloat in [160, 320, 480, 640, 800] {
            let beforeH = vSession.snapshot?.height ?? 0
            scrollTo(x: 0, topY: topY)
            do {
                try await wait("live vertical stitch \(topY)") { (vSession.snapshot?.height ?? 0) > beforeH && !vSession.isBusy }
            } catch {
                let diag = "phase=\(vSession.phase) height=\(vSession.snapshot?.height ?? -1) pos=\(vSession.snapshot?.position ?? -1) err=\(vSession.error ?? "nil") warn=\(vSession.mismatchWarning ?? "nil") status=\(vSession.status)"
                throw failure("live vertical stitch \(topY) failed (\(diag))")
            }
        }
        guard let toolbar = NSApp.windows.first(where: { $0.title == "InkTray · 长截图" && $0.isVisible }),
              let controls = toolbar.contentView else { throw failure("未找到长截图主栏。") }
        let annotations = vSession.annotationDocument
        try RecordingToolbarChecks.click("形状", in: toolbar)
        try await wait("live stitched canvas") { !vSession.isBusy && vSession.annotationSurface != nil }
        guard let surface = vSession.annotationSurface, surface.panel.isVisible else { throw failure("长图原位标注未显示。") }
        surface.scrollView.contentView.scroll(to: CGPoint(x: 0, y: 236))
        surface.scrollView.reflectScrolledClipView(surface.scrollView.contentView)
        let scale = verticalRegion.scale
        func draw(_ tool: MarkTool, _ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) throws {
            annotations.tool = tool
            try ScrollCaptureSessionChecks.drag(surface.canvas, from: CGPoint(x: x * scale, y: y * scale),
                to: CGPoint(x: x2 * scale, y: y2 * scale))
        }
        annotations.lineWidth = 2
        try draw(.rectangle, 62, 298, 220, 323)
        annotations.tool = .arrow
        annotations.lineWidth = 2
        try draw(.arrow, 310, 280, 230, 309)
        annotations.fontSize = 16
        try draw(.text, 303, 259, 303, 259)
        guard let editor = surface.panel.firstResponder as? NSTextView else { throw failure("长图文字未开始编辑。") }
        editor.insertText("重点", replacementRange: NSRange(location: NSNotFound, length: 0))
        annotations.tool = .pen
        annotations.lineWidth = 3
        try draw(.pen, 103, 412, 206, 412)
        annotations.obscureShape = .rectangle
        try draw(.mosaic, 65, 482, 217, 506)
        try await wait("live annotation options") { surface.options.isVisible && annotations.marks.count == 5 }
        try await Task.sleep(for: .milliseconds(350))
        try await captureAnnotationBars(toolbar, options: surface.options, screen: screen, directory: directory)
        for (name, panel) in [("canvas", surface.panel as NSWindow), ("options", surface.options), ("toolbar", toolbar)] {
            guard let content = panel.contentView, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                throw failure("长图标注窗口渲染失败。")
            }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            guard let image = bitmap.cgImage else { throw failure("长图标注窗口没有图像。") }
            try savePNG(image, to: directory.appendingPathComponent("live-scroll-\(name).png"))
        }
        let expectedSize = annotations.size
        let copyLabel = "复制长截图并关闭 (⌘C)"
        let copy = try CaptureSkinChecks.controlCenter(copyLabel, in: controls, window: toolbar)
        let position = toolbar.convertPoint(toScreen: copy)
        vSession.dragToolbar(CGPoint(x: verticalROI.midX - position.x, y: position.y - verticalROI.midY), beginning: true)
        vSession.focus()
        try await Task.sleep(for: .milliseconds(250))
        try require(verticalROI.contains(toolbar.convertPoint(toScreen: copy)) && controls.acceptsFirstMouse(for: nil),
                    "长截图复制按钮未移入画布或不能接收第一次点击。")
        for label in ["贴图 (⌘T)", "保存长截图 (⌘S)", copyLabel, "取消长截图 (Esc)"] {
            let center = try CaptureSkinChecks.controlCenter(label, in: controls, window: toolbar)
            for dx: CGFloat in [-14, 0, 14] {
                let point = toolbar.convertPoint(toScreen: CGPoint(x: center.x + dx, y: center.y))
                try require(NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == toolbar.windowNumber,
                            "画布重新获得焦点后「\(label)」发生点击穿透。")
            }
        }
        try RecordingToolbarChecks.click(copyLabel, in: toolbar)
        try await wait("live vertical finish") { vSession.phase == .finished && verticalResult != nil }
        guard let vImage = verticalResult else { throw failure("真实纵向长截图未产出图像。") }
        guard !toolbar.isVisible, vSession.completionAction == .copy, let data = clipboard.data(forType: .png),
              let copied = NSBitmapImageRep(data: data)?.cgImage else { throw failure("点击复制未关闭长截图并写入 PNG。") }
        try ScrollCaptureChecks.identical(copied, vImage, "剪贴板中的长图与标注结果不一致。")
        try require(CGSize(width: vImage.width, height: vImage.height) == expectedSize &&
                    annotations.marks.map(\.tool) == [.rectangle, .arrow, .text, .pen, .mosaic],
                    "标注改变了长图尺寸或丢失图层。")
        try savePNG(vImage, to: directory.appendingPathComponent("live-scroll-vertical.png"))
        let ocrRequest = VNRecognizeTextRequest()
        ocrRequest.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: vImage).perform([ocrRequest])
        let recognized = (ocrRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        try require(recognized.contains("ROW01") && recognized.contains("ROW18"),
                    "真实纵向长截图文字未完整衔接（识别片段：\(recognized.prefix(120))）")

        // Scroll the owned window without wheel events. Tiny row labels must
        // suffice even when every other pixel repeats and the header stays put.
        let table = LiveScrollDocumentView(frame: docView.frame, horizontal: false)
        table.repeatedRows = true
        scroll.documentView = table
        scrollTo(x: 0, topY: 0)
        try await Task.sleep(for: .milliseconds(300))
        let firstList = try await ScreenCaptureService.capture(region: verticalRegion)
        var lastListFrame = firstList
        var referenceRows: [(offset: Int, pixels: CGImage)] = []
        let list = ScrollCaptureSession(region: verticalRegion, initialImage: firstList) {
            let frame = try await ScreenCaptureService.capture(region: verticalRegion)
            lastListFrame = frame
            return frame
        }
        defer { list.cancel() }
        list.start()
        try await wait("编号列表启动") { list.phase == .capturing && !list.isBusy }
        let offsets: [CGFloat] = [10, 25, 55, 130, 250, 370, 315, 435]
        for topY in offsets {
            scrollTo(x: 0, topY: topY)
            let target = Int(topY * scale)
            do {
                try await wait("列表对齐 \(topY)", timeout: 3) {
                    list.snapshot?.position == target && list.currentFrameMatched && !list.isBusy
                }
                referenceRows.append((target, lastListFrame))
            } catch {
                throw failure("编号列表应对齐 \(target) px，实测 \(list.snapshot?.position ?? -1) px，\(list.status)")
            }
        }
        try await Task.sleep(for: .milliseconds(850))
        try require(list.mismatchWarning == nil && list.currentFrameMatched && !list.waitingForAlignment &&
                    list.snapshot?.height == firstList.height + Int(435 * scale), "静止列表发生了误报或重复拼接。")
        var mergedList: CGImage?
        list.onFinish = { mergedList = $0 }
        list.requestFinish()
        try await wait("编号列表导出") { mergedList != nil }
        guard let result = mergedList else { throw failure("编号列表未能生成长图。") }
        try savePNG(result, to: directory.appendingPathComponent("live-scroll-repeated-list.png"))
        // Exclude the window's left border and the scrollbars. Check every
        // body pixel, including the row numbers near the right edge.
        let body = CGRect(x: scale, y: headerHeight * scale, width: (winFrame.width - 21) * scale,
                          height: (winFrame.height - headerHeight - 20) * scale)
        for (offset, frame) in referenceRows {
            guard let expected = frame.cropping(to: body),
                  let actual = result.cropping(to: body.offsetBy(dx: 0, dy: CGFloat(offset))) else {
                throw failure("编号列表超出长图范围。")
            }
            try ScrollCaptureChecks.identical(actual, expected, "长图中第 \(offset) px 处的正文或编号与原窗口不一致。")
        }

        // 2. Horizontal real SCK capture.
        scroll.documentView = LiveScrollDocumentView(frame: CGRect(x: 0, y: 0, width: 1120, height: 346), horizontal: true)
        scrollTo(x: 0, topY: 0)
        try await Task.sleep(for: .milliseconds(250))
        let horizontalROI = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        let horizontalRegion = try CaptureMediaRegion(globalFrame: horizontalROI)
        let initialH = try await ScreenCaptureService.capture(region: horizontalRegion)
        let hSession = ScrollCaptureSession(region: horizontalRegion, document: ImageDocument(image: initialH), defaultAxis: .horizontal,
                                            targetApplication: nil) { r in
            try await ScreenCaptureService.capture(region: r)
        }
        var horizontalResult: CGImage?
        hSession.onFinish = { horizontalResult = $0 }
        hSession.show()
        hSession.start()
        try await wait("live horizontal start") { hSession.phase == .capturing && !hSession.isBusy }
        for offsetX: CGFloat in [200, 400, 600] {
            let beforeW = hSession.snapshot?.width ?? 0
            scrollTo(x: offsetX, topY: 0)
            try await wait("live horizontal stitch \(offsetX)") { (hSession.snapshot?.width ?? 0) > beforeW && !hSession.isBusy }
        }
        hSession.requestFinish(action: .preview)
        try await wait("live horizontal finish") { hSession.phase == .finished && horizontalResult != nil }
        guard let hImage = horizontalResult else { throw failure("真实横向长截图未产出图像。") }
        try savePNG(hImage, to: directory.appendingPathComponent("live-scroll-horizontal.png"))

        // 3. Real SCK drag-to-extend scan over bottom uncovered area.
        scroll.documentView = docView
        scrollTo(x: 0, topY: 0)
        try await Task.sleep(for: .milliseconds(250))
        let topHalfROI = CGRect(x: verticalROI.minX + 12, y: verticalROI.midY, width: verticalROI.width - 24, height: floor(verticalROI.height / 2) - 16)
        let dragRegion = try CaptureMediaRegion(globalFrame: topHalfROI)
        let initialD = try await ScreenCaptureService.capture(region: dragRegion)
        let dSession = ScrollCaptureSession(region: dragRegion, document: ImageDocument(image: initialD), defaultAxis: .vertical,
                                            targetApplication: nil) { r in
            try await ScreenCaptureService.capture(region: r)
        }
        var dragResult: CGImage?
        dSession.onFinish = { dragResult = $0 }
        dSession.show()
        dSession.start()
        try await wait("live drag start") { dSession.phase == .capturing && !dSession.isBusy }
        let startDragHeight = dSession.snapshot?.height ?? 0
        dSession.dragSelectionFrame(.zero, beginning: true)
        dSession.dragSelectionFrame(CGPoint(x: 24, y: -90), beginning: false)
        dSession.endDragSelectionFrame()
        try await wait("live drag extend") { !dSession.isBusy && (dSession.snapshot?.height ?? 0) > startDragHeight && dSession.dragExtendCompleted }
        dSession.requestFinish(action: .preview)
        try await wait("live drag finish") { dSession.phase == .finished && dragResult != nil }
        guard let dImage = dragResult else { throw failure("真实拖框补全未产出图像。") }
        try savePNG(dImage, to: directory.appendingPathComponent("live-scroll-drag-extended.png"))

        return [
            "evidenceDirectory": directory.path,
            "realScreenCaptureKit": true,
            "accessibilityPreflight": CGPreflightPostEventAccess(),
            "verticalSize": ["width": vImage.width, "height": vImage.height, "initialHeight": initialV.height],
            "horizontalSize": ["width": hImage.width, "height": hImage.height, "initialWidth": initialH.width],
            "dragExtendedSize": ["width": dImage.width, "height": dImage.height, "initialHeight": initialD.height],
            "verticalOCRMatchedTopAndScrolledRows": true,
            "toolbarCopy": "WindowServer hit checks after refocusing canvas, local click and isolated PNG pixel match",
            "repeatedListPositionsInPoints": offsets,
            "repeatedListBodyPixels": "matched every captured viewport, including after rewind",
            "inlineAnnotation": "real stitched background with in-process canvas events and native inline text",
            "scope": "In-process floating NSScrollView with sticky header and scrollbar captured via real ScreenCaptureKit; MediaCapturePanel overlays active and excluded."
        ]
    }

    private static func captureAnnotationBars(_ main: NSWindow, options: NSWindow, screen: NSScreen,
                                              directory: URL) async throws {
        let mainPlate = RecordingToolbarLayout.visibleToolbar(main.frame, skin: .glass)
        let optionsPlate = RecordingToolbarLayout.visibleToolbar(options.frame, skin: .glass)
        let gap = max(mainPlate.minY - optionsPlate.maxY, optionsPlate.minY - mainPlate.maxY)
        try require(abs(gap - CaptureChromeLayout.gap) <= 1 && !mainPlate.intersects(optionsPlate),
                    "长截图两级操作栏间距异常。")
        let frame = main.frame.union(options.frame).insetBy(dx: -18, dy: -14).integral.intersection(screen.frame)
        let background = MediaCapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
        background.backgroundColor = NSColor(srgbRed: 0.49, green: 0.65, blue: 0.80, alpha: 1)
        background.level = .floating
        background.ignoresMouseEvents = true
        background.hasShadow = false
        background.order(.below, relativeTo: main.windowNumber)
        defer { background.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        let image = try await RecordingToolbarChecks.pixels(in: frame, screen: screen, windows: [background, main, options])
        try savePNG(image, to: directory.appendingPathComponent("live-scroll-bars.png"))
    }

    private static func wait(_ label: String, timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure("等待超时：\(label)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

@MainActor private final class StickyHeaderView: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1).setFill()
        bounds.fill()
        NSColor(srgbRed: 0.84, green: 0.87, blue: 0.92, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        ("设计评审群 · 128人" as NSString).draw(at: CGPoint(x: 16, y: 9),
                                        withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                         .foregroundColor: NSColor.black])
    }
}

@MainActor private final class LiveScrollDocumentView: NSView {
    let horizontal: Bool
    var repeatedRows = false
    init(frame: NSRect, horizontal: Bool) { self.horizontal = horizontal; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        if repeatedRows {
            for i in 0..<Int(bounds.height / 30) {
                let y = bounds.height - CGFloat(i + 1) * 30
                NSColor(white: 0.85, alpha: 1).setFill()
                CGRect(x: 10, y: y, width: 380, height: 1).fill()
                let label = String(format: "待处理事项                  已保存                 %03d", i + 1)
                (label as NSString).draw(at: CGPoint(x: 18, y: y + 7),
                    withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                                     .foregroundColor: NSColor.black])
            }
            return
        }
        if horizontal {
            for col in 0..<14 {
                let x = CGFloat(col) * 78 + 14
                let hue = CGFloat((col * 47) % 100) / 100.0
                NSColor(calibratedHue: hue, saturation: 0.45, brightness: 0.92, alpha: 1).setFill()
                let barHeight = CGFloat(140 + ((col * 37) % 120))
                NSBezierPath(roundedRect: CGRect(x: x, y: 40, width: 64, height: barHeight), xRadius: 8, yRadius: 8).fill()
                let tag = String(format: "COL%02d", col + 1)
                (tag as NSString).draw(at: CGPoint(x: x + 8, y: 60),
                                       withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold),
                                                        .foregroundColor: NSColor.black])
            }
            return
        }
        let rowHeight: CGFloat = 46
        let count = Int(bounds.height / rowHeight)
        for index in 0..<count {
            let rowNumber = count - index
            let y = CGFloat(index) * rowHeight
            let hue = CGFloat((rowNumber * 37) % 100) / 100.0
            let bubbleColor = NSColor(calibratedHue: hue, saturation: 0.35, brightness: 0.95, alpha: 1)
            let bubbleWidth = CGFloat(160 + ((rowNumber * 53) % 180))
            let rect = CGRect(x: rowNumber.isMultiple(of: 2) ? 56 : 18, y: y + 7, width: bubbleWidth, height: rowHeight - 14)
            bubbleColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
            let label = String(format: "ROW%02d · 消息正文 #%d", rowNumber, rowNumber * 17)
            (label as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 8),
                                     withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                                                      .foregroundColor: NSColor.black])
        }
    }
}

@MainActor private final class MediaLiveFixtureView: NSView {
    private var animationStep = 0
    override var isOpaque: Bool { true }
    func step() { animationStep += 1; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.08, green: 0.52, blue: 0.60, alpha: 1).setFill(); bounds.fill()
        NSColor.white.setFill(); CGRect(x: 12 + CGFloat(animationStep % 20) * 8, y: 18, width: 18, height: 18).fill()
        ("InkTray 本机媒体检查" as NSString).draw(at: CGPoint(x: 18, y: bounds.height - 38), withAttributes: [.font: NSFont.systemFont(ofSize: 19, weight: .semibold), .foregroundColor: NSColor.white])
        ("普通窗口应保留 · 洋红控制面板应排除" as NSString).draw(at: CGPoint(x: 18, y: bounds.height - 65), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white])
    }
}
