import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Sends window-local events through the real capture toolbar. The movie contains only that toolbar.
@MainActor enum CaptureGlassMotionChecks {
    static func run(view: SelectionView, coordinator: CaptureCoordinator, directory: URL) async throws {
        guard let window = view.window, let host = view.subviews.first(where: { $0.identifier?.rawValue == "capture-toolbar" }),
              let options = view.subviews.first(where: { $0.identifier?.rawValue == "capture-options" }) else {
            throw failure("没有可交互的截图操作栏。")
        }
        // Different tools change the adjacent panel's width. Its rim and shadow can enter
        // the film even though the lens is still. Keep its layout, isolate the main rail's
        // pixels, and restore both surfaces before taking the paired screenshots.
        let optionsAlpha = options.alphaValue
        options.alphaValue = 0
        defer { options.alphaValue = optionsAlpha }
        let original = view.document.tool
        defer { if view.document.tool != original { view.document.tool = original } }
        let pen = try position(.pen, in: host, window: window)
        let obscure = try position(.obscure, in: host, window: window)
        let arrow = try position(.arrow, in: host, window: window)
        let shape = try position(.shape, in: host, window: window)
        let toolbar = view.convert(host.bounds, from: host)
        // Keep both end caps and every action visible, including the rail's outward motion.
        let crop = toolbar.insetBy(dx: -8, dy: -4).intersection(view.bounds).integral
        let frames = GlassEvidenceFrames()
        let film: SCStream?
        var localSampler: Task<Void, Never>?
        if CGPreflightScreenCaptureAccess() {
            film = try await frames.record(window: window, bounds: view.bounds, crop: crop)
        } else {
            film = nil
            localSampler = Task { @MainActor in
                while !Task.isCancelled {
                    if let rep = view.bitmapImageRepForCachingDisplay(in: crop) {
                        view.cacheDisplay(in: crop, to: rep)
                        if let img = rep.cgImage { frames.append(img) }
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        }
        var shapeSelected: CGImage?, obscureSelected: CGImage?
        var events: [String: TimeInterval] = [:]
        var restingPen: (TimeInterval, CGImage)?
        func mark(_ name: String) { events[name] = CMClockGetTime(CMClockGetHostTimeClock()).seconds }
        do {
            try await Task.sleep(for: .milliseconds(300))
            try await tap(pen, in: window)
            try await expect(.pen, in: view)
            try await Task.sleep(for: .milliseconds(700))
            if let frame = frames.latest() { restingPen = (CMClockGetTime(CMClockGetHostTimeClock()).seconds, frame) }
            mark("tapDown")
            try send(.leftMouseDown, at: obscure, to: window)
            try await Task.sleep(for: .milliseconds(65))
            mark("tapUp")
            try send(.leftMouseUp, at: obscure, to: window)
            try await expect(.mosaic, in: view)
            try await Task.sleep(for: .milliseconds(830))
            obscureSelected = frames.latest()
            mark("holdDown")
            try send(.leftMouseDown, at: obscure, to: window)
            try await Task.sleep(for: .milliseconds(330))
            mark("dragStart")
            for index in 1...12 {
                let f = CGFloat(index) / 12
                let point = CGPoint(x: obscure.x + (arrow.x - obscure.x) * f, y: obscure.y + (arrow.y - obscure.y) * f)
                try send(.leftMouseDragged, at: point, to: window)
                try await Task.sleep(for: .milliseconds(34))
            }
            mark("dragUp")
            try send(.leftMouseUp, at: arrow, to: window)
            try await expect(.arrow, in: view)
            try await Task.sleep(for: .milliseconds(550))
            mark("redirectStart")
            try await tap(obscure, in: window)
            try await Task.sleep(for: .milliseconds(35))
            mark("redirectBack")
            try await tap(pen, in: window)
            try await expect(.pen, in: view)
            try await Task.sleep(for: .milliseconds(830))
            mark("adjacentDown")
            try send(.leftMouseDown, at: arrow, to: window)
            try await Task.sleep(for: .milliseconds(65))
            mark("adjacentUp")
            try send(.leftMouseUp, at: arrow, to: window)
            try await expect(.arrow, in: view)
            try await Task.sleep(for: .milliseconds(650))
            mark("end")
            try await tap(shape, in: window)
            try await expect(.rectangle, in: view)
            try await Task.sleep(for: .milliseconds(750))
            shapeSelected = frames.latest()
        } catch {
            localSampler?.cancel(); try? await film?.stopCapture()
            throw error
        }
        localSampler?.cancel(); try await film?.stopCapture()
        try frames.save(to: directory.appendingPathComponent("glass-tool-motion.gif"))
        guard let shapeSelected, let obscureSelected, let start = events["tapDown"], let hold = events["holdDown"] else { throw failure("缺少静止参照帧或点击时间。") }
        let penCenter = view.convert(pen, from: nil)
        let farX = view.convert(obscure, from: nil).x
        try frames.save(to: directory.appendingPathComponent("glass-click.gif"), range: (start - 0.16)...hold)
        if let adjacent = events["adjacentDown"], let end = events["end"] {
            try frames.save(to: directory.appendingPathComponent("glass-adjacent-click.gif"), range: (adjacent - 0.16)...end)
        }
        var evidence = frames.snapshots().filter { $0.0 >= start && $0.0 < (events["end"] ?? hold) }
        if let restingPen { evidence.insert(restingPen, at: 0) }
        try checkMotion(frames: evidence, shapeSelected: shapeSelected, obscureSelected: obscureSelected,
                        crop: crop, pen: penCenter, far: farX,
                        arrow: view.convert(arrow, from: nil).x, events: events, directory: directory)
        guard let focus = CaptureSkinChecks.element("capture-glass-tool-pen", in: host),
              AXUIElementSetAttributeValue(focus, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw failure("无法让实际画笔工具取得键盘焦点。")
        }
        try await Task.sleep(for: .milliseconds(100))
        guard let responder = window.firstResponder as? NSView, responder === host || responder.isDescendant(of: host) else {
            throw failure("画笔按钮未获得 AppKit 键盘焦点。")
        }
        for (code, characters, tool): (UInt16, String, MarkTool) in [(36, "\r", .pen), (124, "\u{F703}", .arrow), (49, " ", .arrow)] {
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code), let passed = coordinator.handleKeyDown(key) else {
                throw failure("全局截图快捷键截获了玻璃工具的键盘输入。")
            }
            window.sendEvent(passed)
            try await Task.sleep(for: .milliseconds(100))
            try await expect(tool, in: view)
        }
        try await tap(shape, in: window)
        try await expect(.rectangle, in: view)
        view.focusForKeyboard()
    }

    private struct LensFrame: Codable {
        let timeMs: Double
        let x: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    /// Locate the two transitions from the fixture photo into the glass on a scan line.
    /// The horizontal line crosses the caps. The vertical one crosses the action buttons'
    /// half of the rail, away from the moving lens.
    private static func railBounds(_ frame: CGImage, scale: CGFloat) throws -> CGRect {
        func edges(horizontal: Bool) throws -> (CGFloat, CGFloat) {
            let count = horizontal ? frame.width : frame.height
            let width = horizontal ? count : 1, height = horizontal ? 1 : count
            let rect = CGRect(x: horizontal ? 0 : frame.width * 3 / 4, y: horizontal ? frame.height / 2 : 0,
                              width: width, height: height)
            guard let line = frame.cropping(to: rect) else { throw failure("无法读取整条玻璃的外缘。") }
            var values = [UInt8](repeating: 0, count: count)
            try values.withUnsafeMutableBytes { bytes in
                guard let ctx = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw failure("无法读取玻璃外缘像素。") }
                ctx.draw(line, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            let depth = min(count / 3, Int(20 * scale))
            func boundary(fromEnd: Bool) -> CGFloat {
                func level(_ i: Int) -> Int { Int(values[fromEnd ? count - i - 1 : i]) }
                let index = (1..<depth).max { level($0) - level($0 - 1) < level($1) - level($1 - 1) } ?? 0
                return CGFloat(fromEnd ? count - index : index) / scale
            }
            return (boundary(fromEnd: false), boundary(fromEnd: true))
        }
        let (left, right) = try edges(horizontal: true), (top, bottom) = try edges(horizontal: false)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Each half uses a real still with the lens parked on the opposite side.
    /// This keeps the shape lens and blue disclosure out of the pen's reference region.
    private static func checkMotion(frames: [(TimeInterval, CGImage)], shapeSelected: CGImage, obscureSelected: CGImage,
                                    crop: CGRect, pen: CGPoint, far: CGFloat, arrow: CGFloat,
                                    events: [String: TimeInterval], directory: URL) throws {
        let scale = CGFloat(shapeSelected.width) / crop.width
        let margin = min(46, abs(far - pen.x) / 4)
        let strip = CGRect(x: min(pen.x, far) - margin, y: pen.y - 26,
                           width: abs(far - pen.x) + margin * 2, height: 52).intersection(crop)
        let region = strip.offsetBy(dx: -crop.minX, dy: -crop.minY)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let cols = Int(region.width), rows = Int(region.height)
        func pixels(_ frame: CGImage) throws -> [UInt8] {
            guard let patch = frame.cropping(to: region), patch.width == cols, patch.height == rows,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw failure("滑片测量区域超出实拍画面。") }
            var bytes = [UInt8](repeating: 0, count: cols * rows * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: cols, height: rows, bitsPerComponent: 8,
                    bytesPerRow: cols * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw failure("无法读取滑片实拍像素。")
                }
                ctx.draw(patch, in: CGRect(x: 0, y: 0, width: cols, height: rows))
            }
            return bytes
        }
        var baseline = try pixels(shapeSelected)
        let penBackground = try pixels(obscureSelected)
        let midpoint = (pen.x + far) / 2
        let split = min(cols, max(0, Int(((midpoint - crop.minX) * scale - region.minX).rounded())))
        let penColumns = pen.x < far ? (0..<split) : (split..<cols)
        for row in 0..<rows {
            let from = (row * cols + penColumns.lowerBound) * 4
            let to = (row * cols + penColumns.upperBound) * 4
            baseline.replaceSubrange(from..<to, with: penBackground[from..<to])
        }
        guard let start = events["tapDown"] else { throw failure("点击起始时间缺失。") }
        let milliseconds = events.mapValues { ($0 - start) * 1000 }
        func outline(_ frame: CGImage, at time: TimeInterval) throws -> LensFrame? {
            let image = try pixels(frame)
            var differences = [Bool](repeating: false, count: cols * rows)
            var rowCounts = [Int](repeating: 0, count: rows)
            var columnCounts = [Int](repeating: 0, count: cols)
            for pixel in differences.indices {
                let i = pixel * 4
                if max(abs(Int(image[i]) - Int(baseline[i])), abs(Int(image[i + 1]) - Int(baseline[i + 1])),
                       abs(Int(image[i + 2]) - Int(baseline[i + 2]))) >= 12 {
                    differences[pixel] = true
                    rowCounts[pixel / cols] += 1
                }
            }
            // The rail's long horizontal edges change as it opens. A single lens
            // covers less than half this strip, even at its widest. Ignore the rows
            // that changed across the rail when measuring the shorter lens outline.
            // Sample the shoulders above and below the icons. Neighbouring glyphs
            // move with the rail and would otherwise merge with the capsule's tips.
            let shoulder: CGFloat = 8
            for y in 0..<rows where rowCounts[y] * 2 < cols &&
                abs((CGFloat(y) + 0.5) - CGFloat(rows) / 2) >= shoulder * scale {
                for x in 0..<cols where differences[y * cols + x] { columnCounts[x] += 1 }
            }
            // The widest contiguous change is the lens. Small detached runs can be a
            // selection-tint change on a distant glyph while the lens is still traveling.
            var longest: ClosedRange<Int>?, firstColumn: Int?, previousColumn = -cols
            for x in columnCounts.indices where columnCounts[x] >= max(2, Int(scale * 1.5)) {
                if x - previousColumn > max(2, Int(scale * 2)) { firstColumn = x }
                if let firstColumn, x - firstColumn + 1 > (longest?.count ?? 0) { longest = firstColumn...x }
                previousColumn = x
            }
            guard let columns = longest, CGFloat(columns.count) / scale > 23 else { return nil }
            let lines = (0..<rows).filter { y in
                guard rowCounts[y] * 2 < cols else { return false }
                return columns.reduce(0) { $0 + (differences[y * cols + $1] ? 1 : 0) } >= max(3, Int(scale * 2.5))
            }
            guard let top = lines.first, let bottom = lines.last else { return nil }
            let x = CGFloat(columns.lowerBound + columns.upperBound + 1) / (scale * 2) + region.minX / scale + crop.minX
            let height = CGFloat(bottom - top + 1) / scale
            let radius = height / 2
            guard radius > shoulder else { return nil }
            // The horizontal chord at the shoulder is shorter than the full capsule.
            let capCorrection = 2 * (radius - sqrt(radius * radius - shoulder * shoulder))
            return LensFrame(timeMs: (time - start) * 1000, x: x, width: CGFloat(columns.count) / scale + capCorrection,
                             height: height)
        }
        let samples = try frames.compactMap { try outline($0.1, at: $0.0) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        struct Trace: Encodable { let eventsMs: [String: Double]; let frames: [LensFrame] }
        try encoder.encode(Trace(eventsMs: milliseconds, frames: samples))
            .write(to: directory.appendingPathComponent("glass-motion-frames.json"))
        guard let rest = samples.last(where: { $0.timeMs < 0 }), abs(rest.x - pen.x) <= 4,
              rest.height >= 16, rest.width >= 32, (1.43...1.88).contains(rest.width / rest.height) else {
            throw failure("实拍画笔静止帧没有可辨识的宽扁玻璃滑片。")
        }
        var report: [String: Any] = ["widthInPoints": rest.width, "heightInPoints": rest.height,
                                     "widthToHeight": rest.width / rest.height]
        func period(_ from: String, _ to: String) -> [LensFrame] {
            samples.filter { $0.timeMs >= milliseconds[from]! && $0.timeMs < milliseconds[to]! }
        }
        let tap = period("tapDown", "holdDown"), held = period("holdDown", "dragStart")
        let drag = period("dragStart", "dragUp"), redirected = period("redirectStart", "adjacentDown")
        let adjacent = period("adjacentDown", "end")
        func settled(_ frames: [LensFrame], at x: CGFloat) -> Bool {
            guard let end = frames.last else { return false }
            return abs(end.x - x) <= 4 && abs(end.width - rest.width) <= 4 && abs(end.height - rest.height) <= 3
        }
        guard settled(tap, at: far), settled(redirected, at: pen.x), settled(adjacent, at: arrow) else {
            throw failure("快速点击或中途反向选择后，滑片没有回到目标工具的静止尺寸和位置。")
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        report["reduceMotion"] = reduced
        if let still = frames.last(where: { $0.0 < start }),
           let heldFrame = frames.last(where: { $0.0 < events["dragStart"]! }),
           let settledFrame = frames.last {
            let before = try railBounds(still.1, scale: scale)
            let during = try railBounds(heldFrame.1, scale: scale)
            let after = try railBounds(settledFrame.1, scale: scale)
            let left = before.minX - during.minX, right = during.maxX - before.maxX
            let tolerance = max(0.8, 1.5 / scale)
            guard abs(before.height - 40) <= max(tolerance, 2 / scale), abs(after.minX - before.minX) <= tolerance,
                  abs(after.maxX - before.maxX) <= tolerance, abs(after.height - before.height) <= tolerance,
                  abs(during.midX - before.midX) <= tolerance, abs(during.midY - before.midY) <= tolerance else {
                throw failure("整条底栏的中心线偏移，或松开后两端未归位。静止 \(before)，按住 \(during)，归位 \(after)。")
            }
            if !reduced {
                guard left >= 2, right >= 2, max(left, right) <= 6, (0.5...3.0).contains(during.height - before.height) else {
                    throw failure("按住时底栏两端和上下缘没有一起展开。静止 \(before)，按住 \(during)。")
                }
                let tapFrames = frames.filter { $0.0 >= start && $0.0 < events["holdDown"]! }
                var expanded = false, returnedAt: TimeInterval?
                for (time, frame) in tapFrames {
                    let rail = try railBounds(frame, scale: scale)
                    if before.minX - rail.minX >= 2, rail.maxX - before.maxX >= 2 { expanded = true }
                    if expanded, abs(rail.minX - before.minX) <= tolerance, abs(rail.maxX - before.maxX) <= tolerance {
                        returnedAt = time
                        break
                    }
                }
                guard let returnedAt, returnedAt <= start + 0.38 else { throw failure("短按后整条底栏未及时收回。") }
                report["railTapRestMs"] = (returnedAt - start) * 1000
            } else {
                guard abs(left) <= tolerance, abs(right) <= tolerance, abs(during.height - before.height) <= tolerance else {
                    throw failure("开启减少动态效果时整条底栏仍在伸缩。")
                }
            }
            report["railAtRestHeightPt"] = before.height
            report["railLeftExpansionPt"] = left
            report["railRightExpansionPt"] = right
            report["railHeightGrowthPt"] = during.height - before.height
            report["railCenterShiftXPt"] = during.midX - before.midX
            report["railCenterShiftYPt"] = during.midY - before.midY
        }
        if !reduced {
            // The reference expands in both axes, carries the enlarged lens to the new
            // icon, then gradually returns to rest. A wide static fill or a mid-flight
            // shrink followed by a second pulse cannot satisfy these checks.
            func lifted(_ f: LensFrame) -> Bool { f.width >= rest.width * 1.17 && f.height >= rest.height * 1.17 }
            let travel = tap.filter { (0.20...0.82).contains(($0.x - pen.x) / (far - pen.x)) }
            let arrival = tap.filter { abs($0.x - far) < 7 && $0.timeMs > milliseconds["tapUp"]! }
            guard travel.count >= 2, travel.contains(where: lifted),
                  arrival.contains(where: lifted), let lastHeld = held.last, lifted(lastHeld),
                  lastHeld.width >= rest.width * 1.18 else {
                throw failure("实拍快速点击未同时呈现途中放大、到站保持及按住状态的玻璃，详见 glass-motion-frames.json。")
            }
            if let peak = travel.firstIndex(where: lifted),
               travel[peak...].contains(where: { $0.width < rest.width * 1.04 || $0.height < rest.height * 1.04 }) {
                throw failure("玻璃滑片在到达前缩回了静止尺寸。")
            }
            guard drag.contains(where: { (0.25...0.75).contains(($0.x - far) / (arrow - far)) && lifted($0) }),
                  redirected.contains(where: { $0.x > arrow + (far - arrow) * 0.18 }),
                  redirected.contains(where: { $0.timeMs > milliseconds["redirectBack"]! && $0.x < arrow - 5 }) else {
                throw failure("拖动中未保持放大的透镜，或快速反向时未看到连续的往返移动。")
            }
            guard let nearArrival = adjacent.first(where: { abs($0.x - arrow) < 4 && lifted($0) }),
                  let farArrival = tap.first(where: { abs($0.x - far) < 4 && lifted($0) }),
                  let nearRest = adjacent.first(where: { $0.timeMs > nearArrival.timeMs && settled([$0], at: arrow) }),
                  let farRest = tap.first(where: { $0.timeMs > farArrival.timeMs && settled([$0], at: far) }) else {
                throw failure("相邻和跨格点击均应先到达放大状态，随后恢复到静止尺寸。")
            }
            let nearArrivalMs = nearArrival.timeMs - milliseconds["adjacentDown"]!
            guard nearArrivalMs < farArrival.timeMs else { throw failure("相邻切换的到达时间应短于跨四格切换。") }
            report["adjacentArrivalMs"] = nearArrivalMs
            report["adjacentRestMs"] = nearRest.timeMs - milliseconds["adjacentDown"]!
            report["fourCellArrivalMs"] = farArrival.timeMs
            report["fourCellRestMs"] = farRest.timeMs
            report["tapPeakWidthRatio"] = (tap.map(\.width).max() ?? 0) / rest.width
            report["tapPeakHeightRatio"] = (tap.map(\.height).max() ?? 0) / rest.height
            report["enlargedArrivalFrames"] = arrival.filter(lifted).count
            report["inFlightFrames"] = travel.count
        }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("glass-selection.json"))
    }

    static func position(_ item: CaptureMainToolbarItem, in root: NSView, window: NSWindow) throws -> CGPoint {
        let name = item.isSkinDrawingTool ? "capture-glass-tool-" + item.rawValue : item.title
        guard let element = CaptureSkinChecks.element(name, in: root),
              let screenTop = NSScreen.screens.first?.frame.maxY else { throw failure("未找到真实玻璃工具「\(item.title)」。") }
        var rawPosition: CFTypeRef?, rawSize: CFTypeRef?, origin = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &rawPosition) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &rawSize) == .success,
              let p = rawPosition, let s = rawSize, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0 else {
            throw failure("无法读取「\(item.title)」的实际命中范围。")
        }
        let location = window.convertPoint(fromScreen: CGPoint(x: origin.x + size.width / 2, y: screenTop - origin.y - size.height / 2))
        guard root.bounds.contains(root.convert(location, from: nil)) else { throw failure("「\(item.title)」命中范围超出操作栏。") }
        return location
    }

    private static func send(_ type: NSEvent.EventType, at point: CGPoint, to window: NSWindow) throws {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
            throw failure("无法创建窗口专属指针事件。")
        }
        window.sendEvent(event)
    }
    private static func tap(_ point: CGPoint, in window: NSWindow) async throws {
        try send(.leftMouseDown, at: point, to: window)
        try await Task.sleep(for: .milliseconds(75))
        try send(.leftMouseUp, at: point, to: window)
    }
    private static func expect(_ tool: MarkTool, in view: SelectionView) async throws {
        for _ in 0..<12 {
            if view.document.tool == tool { return }
            try await Task.sleep(for: .milliseconds(18))
        }
        throw failure("窗口内输入预期工具 \(tool.rawValue)，结果为 \(view.document.tool.rawValue)。")
    }
    fileprivate nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "CaptureGlassMotionChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

final class GlassEvidenceFrames: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "InkTray.glass-evidence")
    var crop = CGRect.zero, bounds = CGRect.zero
    private var frames: [(TimeInterval, CGImage)] = []
    private let render = CIContext(options: [.cacheIntermediates: false])

    @MainActor func record(window: NSWindow, bounds: CGRect, crop: CGRect) async throws -> SCStream {
        let available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let own = available.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) &&
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }) else { throw CaptureGlassMotionChecks.failure("无法定位自检的截图窗口。") }
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.capturesAudio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        if let parent = window.parent {
            // A desktopIndependentWindow stream of an attached child can return its entire
            // parent scaled to the child's size. Crop the actual display composite instead.
            guard let screen = window.screen, let display = available.displays.first(where: {
                $0.displayID == ScreenCaptureService.screenID(screen)
            }), let parentWindow = available.windows.first(where: {
                $0.windowID == CGWindowID(parent.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            }) else { throw CaptureGlassMotionChecks.failure("未取得附属菜单的显示器或父窗口。") }
            filter = SCContentFilter(display: display, including: [parentWindow, own])
            let frame = window.frame
            config.sourceRect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                                       width: frame.width, height: frame.height)
            config.ignoreShadowsDisplay = false
            config.ignoreGlobalClipDisplay = false
            config.width = Int((frame.width * screen.backingScaleFactor).rounded())
            config.height = Int((frame.height * screen.backingScaleFactor).rounded())
        } else {
            filter = SCContentFilter(desktopIndependentWindow: own)
            config.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
            config.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
        }
        self.crop = crop
        self.bounds = bounds
        let capture = SCStream(filter: filter, configuration: config, delegate: nil)
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await capture.startCapture()
        return capture
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let frame = CIImage(cvPixelBuffer: buffer)
        let sx = frame.extent.width / bounds.width, sy = frame.extent.height / bounds.height
        let roi = CGRect(x: crop.minX * sx, y: (bounds.height - crop.maxY) * sy, width: crop.width * sx, height: crop.height * sy).integral
        if let screenshot = render.createCGImage(frame, from: roi) {
            let ticks = attachments.first?[.displayTime] as? NSNumber
            let displayed = ticks.map { CMClockMakeHostTimeFromSystemUnits($0.uint64Value).seconds }
            append(screenshot, at: displayed ?? CMClockGetTime(CMClockGetHostTimeClock()).seconds)
        }
    }
    func append(_ image: CGImage, at time: TimeInterval = CMClockGetTime(CMClockGetHostTimeClock()).seconds) {
        frames.append((time, image))
    }
    func latest() -> CGImage? { queue.sync { frames.last?.1 } }
    func snapshots() -> [(TimeInterval, CGImage)] { queue.sync { frames } }
    func save(to file: URL, range: ClosedRange<TimeInterval>? = nil, minimumFrames: Int = 6) throws {
        // GIF delays are quantized to centiseconds. Keep the 60 Hz measurements
        // intact but export at up to 30 fps to retain the actual click duration.
        var captured: [(TimeInterval, CGImage)] = []
        let all = snapshots()
        if let range, let still = all.last(where: { $0.0 <= range.lowerBound }) {
            // ScreenCaptureKit skips unchanged frames. Preserve the resting lead-in
            // so a one-click movie starts before the first visible movement.
            captured.append((range.lowerBound, still.1))
        }
        for frame in all where range?.contains(frame.0) ?? true {
            if let previous = captured.last, frame.0 - previous.0 < 0.029 { continue }
            captured.append(frame)
        }
        guard captured.count >= minimumFrames, let gif = CGImageDestinationCreateWithURL(file as CFURL, UTType.gif.identifier as CFString, captured.count, nil) else {
            throw CaptureGlassMotionChecks.failure("真实滑片没有产生足够的录制帧。")
        }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, pair) in captured.enumerated() {
            let origin = captured[0].0
            let startTick = ((pair.0 - origin) * 100).rounded()
            let endTick = index + 1 < captured.count ? ((captured[index + 1].0 - origin) * 100).rounded() : startTick + 45
            let duration = (endTick - startTick) / 100
            CGImageDestinationAddImage(gif, pair.1, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: duration]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(gif) else { throw CaptureGlassMotionChecks.failure("滑片实录 GIF 编码失败。") }
    }
}
