import AppKit
import InktrayCore

/// Generated data only. Exercise real AppKit view methods, Vision and final
/// output pixels without reading the user's desktop, clipboard or settings.
@MainActor enum PrivacyEditingChecks {
    static func run(output: URL) async throws {
        guard let screen = NSScreen.main else { throw CoreError.message("缺少显示器") }
        var settings = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        try require(!settings.smartPrivacyEnabled && !UserSettings().smartPrivacyEnabled, "隐私功能必须默认关闭")
        let overlap = "a13812345678@example.com"
        let ranges = SmartPrivacyDetector.matches(in: overlap)
        try require(ranges.count == 1 && String(overlap[ranges[0]]) == overlap, "未合并相交的匹配项")
        try require(SmartPrivacyDetector.matches(in: "电话 +86 138 1234 5678，邮箱 demo@example.org，证件 11010119900101001X").count == 3,
                    "手机、邮箱或证件识别失败")
        try require(SmartPrivacyDetector.matches(in: "订单 4827 · 2026-12-15").isEmpty, "普通订单被误判")
        settings.captureMagnifier = false; settings.captureWindowDetection = false
        let image = try fixture(screen.frame.size)
        try edit(image, screen: screen, settings: settings)
        settings.smartPrivacyEnabled = true
        let encoded = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(UserSettings.self, from: encoded)
        try require(restored.smartPrivacyEnabled, "隐私设置未保存")
        let coordinator = CaptureCoordinator(settings: restored, initialDisplayID: ScreenCaptureService.screenID(screen))
        defer { coordinator.cancel() }
        var result: ImageDocument?
        coordinator.onFinish = { doc, _, _ in result = doc }
        coordinator.startFixture(image)
        guard let view = coordinator.currentSelectionView else { throw CoreError.message("未创建截图画布") }
        let region = CGRect(x: 80, y: 88, width: 580, height: 266)
        view.selection = region
        view.onChange?()
        let review = view.privacyReview
        view.onComplete?()
        try require(review.scanning && result == nil, "隐私检查期间提前输出")
        for _ in 0..<300 where review.scanning { try await Task.sleep(for: .milliseconds(50)) }
        let boxes = review.candidates
        guard boxes.count >= 2 else { throw CoreError.message("生成图片中未同时定位到手机和邮件，命中 \(boxes.count) 处") }
        try require(boxes.allSatisfy(region.contains), "隐私框超出选区")
        view.onComplete?()
        try require(result == nil, "未经确认的候选区域提前输出")
        let candidate = CGPoint(x: boxes[0].midX, y: boxes[0].midY)
        try require(review.toggle(at: candidate) && review.toggle(at: candidate), "不能切换候选区域")
        if let bar = view.subviews.first(where: { $0.identifier?.rawValue == "capture-privacy" }) {
            try require(!bar.frame.isEmpty && view.bounds.contains(bar.frame) &&
                        !view.subviews.contains { $0 !== bar && !$0.isHidden && $0.frame.intersects(bar.frame) }, "隐私工具栏遮挡其他控件")
        } else { throw CoreError.message("缺少隐私检查操作栏") }
        view.layoutSubtreeIfNeeded()
        let frame = CGRect(x: 0, y: 0, width: min(860, view.bounds.width), height: min(470, view.bounds.height))
        if let rep = view.bitmapImageRepForCachingDisplay(in: frame) {
            view.cacheDisplay(in: frame, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("privacy.png"))
        }
        _ = coordinator.handleKeyDown(try key(36, view, flags: .command))
        try require(review.approved(in: view) && view.document.marks.count == boxes.count, "确认遮挡未生效")
        guard let flat = view.croppedImage() else { throw CoreError.message("无法导出遮挡图") }
        let sampler = CapturePixelSampler(image: flat)
        for box in boxes {
            let color = sampler.color(atPixelX: Int(box.midX - region.minX), y: Int(box.midY - region.minY))
            try require(color?.alphaComponent == 1 && color?.redComponent == 0, "遮挡没有写入导出图")
        }
        let text = try await Task.detached { try SystemOCR.recognize(flat) }.value
        try require(!text.contains("1381234") && !text.lowercased().contains("example") && text.contains("4827"),
                    "遮挡后 OCR 仍读出敏感信息或误遮正常文字")
        try ImageExport.encoded(flat, jpeg: false)?.write(to: output.appendingPathComponent("redacted.png"))
        view.document.undo()
        try require(view.document.marks.isEmpty && !review.approved(in: view), "撤销遮挡后错误复用旧检查")
        view.onComplete?()
        try require(review.scanning && result == nil, "撤销后绕过重新检查")
        view.document.redo()
        review.prepare(in: view)
        review.skip()
        try require(review.approved(in: view), "主动跳过不可用")
        view.onComplete?()
        try require(result?.image.width == 580 && result?.image.height == 266, "导出选区尺寸不正确")
        let report: [String: Any] = ["visionCandidates": boxes.count, "defaultOff": true, "redactedOCR": true,
            "moveResizeColorDeleteUndo": true, "pendingAndUndoGuard": true, "source": "Generated AppKit and Vision fixtures"]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"))
    }

    private static func edit(_ image: CGImage, screen: NSScreen, settings: UserSettings) throws {
        let coordinator = CaptureCoordinator(settings: settings, initialDisplayID: ScreenCaptureService.screenID(screen))
        defer { coordinator.cancel() }
        coordinator.startFixture(image)
        guard let view = coordinator.currentSelectionView else { throw CoreError.message("缺少标注画布") }
        let doc = view.document
        let start = CGPoint(x: 210, y: 150), end = CGPoint(x: 240, y: 170)
        let box = ImageMark(tool: .rectangle, points: [CGPoint(x: 140, y: 150), CGPoint(x: 310, y: 240)], color: .red, width: 3)
        let arrow = ImageMark(tool: .arrow, points: [CGPoint(x: 180, y: 320), CGPoint(x: 330, y: 320)], color: .red, width: 3)
        doc.append(box); doc.append(arrow)
        var exported = false
        coordinator.onFinish = { _, _, _ in exported = true }
        view.mouseDown(with: try mouse(.leftMouseDown, start, view))
        view.mouseDragged(with: try mouse(.leftMouseDragged, end, view))
        view.onComplete?()
        try require(!exported && doc.marks[0].points == box.points, "拖动过程中提交了旧标注")
        view.mouseUp(with: try mouse(.leftMouseUp, end, view))
        try require(doc.marks[0].rect == box.rect.offsetBy(dx: 30, dy: 20) && doc.marks[1].points == arrow.points,
                    "无法移动早期标注或误改了后续箭头")
        let corner = CGPoint(x: 340, y: 260)
        try drag(corner, CGPoint(x: 370, y: 270), view)
        try require(doc.marks[0].rect.maxX == 370, "无法拖动之前的矩形手柄")
        doc.undo()
        try require(doc.marks[0].rect.maxX == 340, "单次拖动没有合并撤销")
        guard let menu = view.menu(for: try mouse(.rightMouseDown, end, view)), let palette = menu.items.first?.submenu,
              let blue = palette.items.firstIndex(where: { $0.title == "蓝色" }) else { throw CoreError.message("右键缺少改色功能") }
        palette.performActionForItem(at: blue)
        try require(doc.marks[0].color.usingColorSpace(.sRGB)!.blueComponent > 0.5, "改色失败")
        _ = coordinator.handleKeyDown(try key(51, view))
        try require(doc.marks.count == 1 && doc.marks[0].id == arrow.id, "Delete 删除的标注不正确")
        doc.undo()
        try drag(CGPoint(x: 250, y: 320), CGPoint(x: 250, y: 320), view)
        try drag(CGPoint(x: 330, y: 320), CGPoint(x: 380, y: 340), view)
        try require(doc.marks[1].points.last == CGPoint(x: 380, y: 340), "箭头端点调整失败")
        try require(!view.privacyReview.scanning && !view.privacyReview.isPending, "默认关闭时启动了隐私检查")
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ view: SelectionView) throws -> NSEvent {
        guard let window = view.window, let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw CoreError.message("无法构造鼠标事件") }
        return event
    }

    private static func key(_ code: UInt16, _ view: SelectionView, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        guard let window = view.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
        else { throw CoreError.message("无法构造键盘事件") }
        return event
    }

    private static func drag(_ a: CGPoint, _ b: CGPoint, _ view: SelectionView) throws {
        view.mouseDown(with: try mouse(.leftMouseDown, a, view))
        view.mouseDragged(with: try mouse(.leftMouseDragged, b, view))
        view.mouseUp(with: try mouse(.leftMouseUp, b, view))
    }

    private static func fixture(_ size: CGSize) throws -> CGImage {
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreError.message("无法生成样图") }
        c.setFillColor(NSColor.white.cgColor)
        c.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for (i, text) in ["13812345678", "demo@example.com", "ORDER 4827"].enumerated() {
            (text as NSString).draw(at: CGPoint(x: 125, y: size.height - 165 - CGFloat(68*i)),
                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 32, weight: .medium), .foregroundColor: NSColor.black])
        }
        guard let image = c.makeImage() else { throw CoreError.message("无法生成样图") }
        return image
    }

    private static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw CoreError.message(message) }
    }
}
