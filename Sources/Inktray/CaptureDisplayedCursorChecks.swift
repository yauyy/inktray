import AppKit
import ApplicationServices
import Carbon

/// Compare the cursor published by WindowServer with AppKit's native image and hotspot.
/// All injected input targets a verified owned test window. Only cursor artwork is saved.
@MainActor final class CaptureDisplayedCursorChecks {
    func run(model: AppModel, screen: NSScreen, directory: URL) async throws -> [String: Any] {
        guard CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess() else { throw failure("实屏验收需要现有录屏与投递事件权限。") }
        let originalPointer = CGEvent(source: nil)?.location
        let previousApp = NSWorkspace.shared.frontmostApplication
        defer { if let originalPointer { CGWarpMouseCursorPosition(originalPointer) }; previousApp?.activate() }
        guard let binary = Bundle.main.executableURL else { throw failure("无法准备非激活截图窗口。") }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("inktray-foreign-cursor-\(UUID())")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let helper = Process()
        helper.executableURL = binary; helper.arguments = ["--capture-appearance-source", "--cursor-check-backdrop", "--output", temporary.path]
        helper.standardOutput = FileHandle.nullDevice
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate(); helper.waitUntilExit() }
        }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: temporary.appendingPathComponent("ready.json").path) { break }
            try await pause(50)
        }
        try require(helper.isRunning && NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier,
                    "独立辅助程序未成为前台应用。")
        let shortcuts = GlobalShortcuts()
        var deliveries = 0
        shortcuts.onAction = { action in
            guard action == .capture else { return }
            deliveries += 1
            model.captureRegion()
        }
        shortcuts.install()
        defer { shortcuts.stop() }
        let key = CGKeyCode(kVK_ANSI_9)
        try shortcuts.apply(["capture": ShortcutBinding(keyCode: UInt32(key), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey), key: "9")])
        let middle = CGPoint(x: screen.frame.midX, y: screenTop - screen.frame.midY)
        CGWarpMouseCursorPosition(middle)
        let helperWindow = NSWindow.windowNumber(at: CGPoint(x: middle.x, y: screenTop - middle.y), belowWindowWithWindowNumber: 0)
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(helperWindow)) as? [[String: Any]]
        try require(info?.first?[kCGWindowOwnerPID as String] as? pid_t == helper.processIdentifier,
                    "快捷键前的指针位置未落在验收辅助窗口内。")
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: middle, mouseButton: .left)?.post(tap: .cghidEventTap)
        try await pause(80)
        try require(NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier, "发送测试快捷键前辅助进程已离开前台。")
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: key, keyDown: down) else { throw failure("无法创建截图快捷键事件。") }
            event.flags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            event.post(tap: .cghidEventTap)
        }
        func readyView() -> SelectionView? {
            NSApp.windows.compactMap { $0.isVisible ? $0.contentView as? SelectionView : nil }
                .first { $0.isImageReady && ScreenCaptureService.screenID($0.screen) == ScreenCaptureService.screenID(screen) }
        }
        for _ in 0..<120 where readyView() == nil { try await pause(40) }
        guard deliveries == 1, let view = readyView(), let window = view.window else { throw failure("测试快捷键未打开已获取实屏图像的截图浮层。delivered=\(deliveries)，capturing=\(model.isCapturing)，error=\(model.error ?? "无")") }
        defer { _ = view.onEscape?() }
        var samples: [String] = []
        func observe(_ label: String, _ cursor: NSCursor, at point: CGPoint) throws {
            try guardTarget(point, window: window)
            guard let position = CGEvent(source: nil)?.location, hypot(position.x - point.x, position.y - point.y) < 2,
                  let actual = NSCursor.currentSystem else { throw failure("\(label) 无法在指定位置读取 WindowServer 光标。") }
            let expectedPixels = try cursorPixels(cursor)
            let actualPixels = try cursorPixels(actual)
            let error = Self.distance(expectedPixels, actualPixels)
            let hotspot = hypot(actual.hotSpot.x - cursor.hotSpot.x, actual.hotSpot.y - cursor.hotSpot.y)
            guard let data = actual.image.tiffRepresentation, let image = NSBitmapImageRep(data: data),
                  let png = image.representation(using: .png, properties: [:]) else { throw failure("无法编码窗口服务器光标。") }
            try png.write(to: directory.appendingPathComponent("native-" + label + ".png"))
            try require(error < 7 && hotspot <= 1.5, "\(label) 的光标与预期原生图像不符，平均像素差 \(error)，热点 \(actual.hotSpot) / \(cursor.hotSpot)。")
            samples.append(label)
        }
        try await pause(180)
        try observe("stationary", .crosshair, at: middle)
        let start = CGPoint(x: middle.x - 142, y: middle.y - 78)
        let end = CGPoint(x: middle.x + 142, y: middle.y + 78)
        try move(to: start, over: window); try await pause(90)
        try send(.leftMouseDown, at: start, over: window)
        do {
            try drag(to: end, over: window); try await pause(100)
            try observe("selecting", .crosshair, at: end)
        } catch { try? send(.leftMouseUp, at: end, over: window); throw error }
        try send(.leftMouseUp, at: end, over: window); try await pause(180)
        try require(abs(view.selection.width - (end.x-start.x)) < 2 && abs(view.selection.height - (end.y-start.y)) < 2, "真实拖动未得到预期选区。")
        let handles: [(String, CGPoint, NSCursor.FrameResizePosition)] = [
            ("top-left", start, .topLeft), ("top-right", CGPoint(x: end.x, y: start.y), .topRight),
            ("left-edge", CGPoint(x: start.x, y: middle.y), .left), ("top-edge", CGPoint(x: middle.x, y: start.y), .top)
        ]
        for (label, point, direction) in handles {
            try move(to: point, over: window); try await pause(120)
            try observe(label, .frameResize(position: direction, directions: .all), at: point)
        }
        try move(to: middle, over: window); try await pause(100)
        try observe("selection", .arrow, at: middle)
        try send(.leftMouseDown, at: middle, over: window)
        do {
            try await pause(120)
            try observe("holding", .closedHand, at: middle)
        } catch { try? send(.leftMouseUp, at: middle, over: window); throw error }
        try send(.leftMouseUp, at: middle, over: window); try await pause(120)
        try observe("released", .arrow, at: middle)
        guard let button = CaptureSkinChecks.element("画笔", in: view),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { throw failure("截图操作栏的画笔按钮无法点按。") }
        try await pause(120)
        try require(view.document.tool == .pen, "未能切换到画笔。")
        let penPoint = CGPoint(x: middle.x + 30, y: middle.y - 20)
        try move(to: penPoint, over: window); try await pause(120)
        try observe("pen", .crosshair, at: penPoint)
        view.document.tool = .mosaic
        view.document.obscureShape = .brush
        view.document.brushSize = 28
        try move(to: middle, over: window); try await pause(120)
        let brushCursor = AnnotationCursor().cursor(document: view.document, pending: nil)
        try require(brushCursor.image.size.width >= 28, "马赛克光标未反映笔刷直径。")
        try observe("obscure-brush", brushCursor, at: middle)
        try require(NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier, "截图操作抢占了原前台应用。")
        return ["windowServerSamples": samples, "globalShortcutDelivered": deliveries, "foreignProcessInFront": true,
                "screenCaptureKit": true, "toolbar": model.settings.captureToolbarSkin.rawValue, "displays": NSScreen.screens.count]
    }

    private func drag(to point: CGPoint, over window: NSWindow) throws {
        try guardTarget(point, window: window)
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left) else {
            throw failure("无法创建选区拖动事件。")
        }
        CGWarpMouseCursorPosition(point)
        event.post(tap: .cghidEventTap)
    }

    private var screenTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private func guardTarget(_ point: CGPoint, window: NSWindow) throws {
        let appKit = CGPoint(x: point.x, y: screenTop - point.y)
        let owningSeat = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() || (window is CaptureWindow && window.isKeyWindow)
        let topWindow = NSWindow.windowNumber(at: appKit, belowWindowWithWindowNumber: 0)
        try require(owningSeat && window.isVisible && window.isOnActiveSpace && topWindow == window.windowNumber,
                    "目标点 \(point) 不在自检窗口内，停止输入（own=\(window.windowNumber)，hitOwn=\(topWindow == window.windowNumber)，frontOwn=\(owningSeat)，key=\(window.isKeyWindow)，bounds=\(window.frame)）。")
    }

    private func move(to point: CGPoint, over window: NSWindow) throws {
        try guardTarget(point, window: window)
        guard let motion = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else { throw failure("无法移动自检鼠标。") }
        CGWarpMouseCursorPosition(point)
        motion.post(tap: .cghidEventTap)
    }

    private func send(_ kind: CGEventType, at point: CGPoint, over window: NSWindow) throws {
        try guardTarget(point, window: window)
        guard let position = CGEvent(source: nil)?.location, hypot(position.x - point.x, position.y - point.y) < 2 else {
            throw failure("鼠标已移出自检点，已停止输入。")
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left) else { throw failure("无法创建鼠标事件。") }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        // A PID-only synthetic event skips WindowServer's physical button routing. Ownership and
        // current position are both checked immediately before dispatch to the real local window.
        event.post(tap: .cghidEventTap)
    }

    private func cursorPixels(_ cursor: NSCursor) throws -> [UInt8] {
        guard let data = cursor.image.tiffRepresentation, let cg = NSBitmapImageRep(data: data)?.cgImage else { throw failure("无法读取当前系统指针。") }
        return try Self.bitmap(cg, size: 32)
    }
    private static func bitmap(_ image: CGImage, size: Int) throws -> [UInt8] {
        try render(size) { $0.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size)) }
    }
    private static func render(_ size: Int, draw: (CGContext) -> Void) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        try pixels.withUnsafeMutableBytes { memory in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(data: memory.baseAddress, width: size, height: size,
                  bitsPerComponent: 8, bytesPerRow: size * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NSError(domain: "self-check.cursor", code: 1) }
            ctx.interpolationQuality = .high; draw(ctx)
        }
        return pixels
    }
    private static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }
    private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    private func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private func failure(_ message: String) -> NSError { NSError(domain: "self-check.displayed-cursor", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
