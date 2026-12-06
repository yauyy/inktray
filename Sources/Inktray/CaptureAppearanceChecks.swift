import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

/// Opt-in diagnostics for real WindowServer framing. Only crops fully covered
/// by this process's own flat fixture backdrop are written to disk. No input,
/// microphone request, TCC request/reset or unrelated application control.
@MainActor enum CaptureAppearanceChecks {
    private static var sourceOwner: AppearanceSourceOwner?

    /// Called only by the dedicated early-main helper flag. Keep these objects
    /// alive across app.run(); this process never opens the normal app session.
    static func runSource(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        sourceOwner = try AppearanceSourceOwner(directory: directory)
        sourceOwner?.show()
    }

    /// The child owns only generated fixture windows. It deliberately remains
    /// a different process so capture startup must deactivate that process.
    static func run(directory: URL) async throws -> [String: Any] {
        guard let executable = Bundle.main.executableURL else { throw failure("无法定位本签名应用的可执行文件。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourceDirectory = directory.appendingPathComponent("source-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let logURL = sourceDirectory.appendingPathComponent("helper.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = ["--capture-appearance-source", "--output", sourceDirectory.path]
        helper.standardOutput = log; helper.standardError = log
        let previousKey = NSApp.keyWindow
        var coordinator: CaptureCoordinator?
        var didLaunch = false
        defer {
            coordinator?.cancel()
            if didLaunch {
                // Only this exact Process instance was launched by the check.
                // The helper installs no signal handlers and owns no user data.
                if helper.isRunning { helper.terminate() }
                helper.waitUntilExit()
            }
            if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) }
        }
        try helper.run(); didLaunch = true
        let readyURL = sourceDirectory.appendingPathComponent("ready.json")
        var descriptor: AppearanceSourceDescriptor?
        for _ in 0..<240 {
            guard helper.isRunning else { throw failure("边框诊断辅助进程在就绪前退出，请查看 helper.log。") }
            if let data = try? Data(contentsOf: readyURL), let ready = try? JSONDecoder().decode(AppearanceSourceDescriptor.self, from: data) {
                descriptor = ready; break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let descriptor, descriptor.pid == helper.processIdentifier,
              let screen = NSScreen.screens.first(where: { ScreenCaptureService.screenID($0) == descriptor.displayID }),
              screen.frame == descriptor.screenFrame, abs(screen.backingScaleFactor - descriptor.scale) < 0.001,
              descriptor.backdropFrame.contains(descriptor.roi) else { throw failure("边框诊断辅助进程未在当前显示器就绪，或显示器几何已经变化。") }
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard frontBefore == helper.processIdentifier else { throw failure("测试辅助进程未处于前台，无法诊断跨应用激活切换。") }
        let sourceStateURL = sourceDirectory.appendingPathComponent("state.json")
        let sourceBefore = try readState(sourceStateURL)
        let beforeScreen = try await ScreenCaptureService.capture(screen, showsCursor: false)
        let before = try crop(beforeScreen, globalRect: descriptor.roi, screen: screen)
        let frameInCrop = pixelRect(descriptor.frame, relativeTo: descriptor.roi, scale: descriptor.scale)
        let contentInCrop = pixelRect(descriptor.contentFrame.insetBy(dx: 24, dy: 24), relativeTo: descriptor.roi, scale: descriptor.scale)
        let first = try Pixels(before)
        let beforeMetrics = metrics(first, frame: frameInCrop, content: contentInCrop, scale: descriptor.scale)
        try save(before, to: directory.appendingPathComponent("appearance-before.png"))
        // Compare API/configuration variants while the helper is still the
        // active application, so focus changes cannot explain their pixels.
        let captureMethods = try await captureMethodDiagnostics(screen: screen, descriptor: descriptor,
            directory: directory, reference: first, referenceMetrics: beforeMetrics,
            frameInCrop: frameInCrop, contentInCrop: contentInCrop, stateURL: sourceStateURL)

        var settings = UserSettings()
        settings.captureWindowDetection = false; settings.captureMagnifier = false; settings.captureInfo = false
        let session = CaptureCoordinator(settings: settings, initialDisplayID: descriptor.displayID)
        coordinator = session
        try await session.start()
        guard let selection = session.currentSelectionView, selection.isImageReady else { throw failure("真实截图浮层未获得桌面像素。") }
        let frontAfter = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let parentAfter = state(ordinary: nil, overlay: selection.window)
        let after = try crop(selection.image, globalRect: descriptor.roi, screen: screen)
        let second = try Pixels(after)
        guard first.width == second.width, first.height == second.height else { throw failure("启动前后诊断图片尺寸不一致。") }
        let afterMetrics = metrics(second, frame: frameInCrop, content: contentInCrop, scale: descriptor.scale)
        try save(after, to: directory.appendingPathComponent("appearance-after.png"))
        var sourceAfter = (try? readState(sourceStateURL)) ?? [:]
        for _ in 0..<40 where sourceAfter["applicationIsActive"] as? Bool != false {
            try await Task.sleep(for: .milliseconds(25))
            sourceAfter = (try? readState(sourceStateURL)) ?? sourceAfter
        }
        let configuration = SCStreamConfiguration()
        return [
            "realScreenCaptureKit": true, "sourceMode": "isolated helper process of this signed executable",
            "permissionPreflight": CGPreflightScreenCaptureAccess(),
            "parentPID": ProcessInfo.processInfo.processIdentifier, "helperPID": descriptor.pid,
            "frontmostPIDBefore": frontBefore.map(Int.init) ?? -1, "frontmostPIDAfter": frontAfter.map(Int.init) ?? -1,
            "frontmostChangedFromHelperToParent": frontBefore == descriptor.pid && frontAfter == ProcessInfo.processInfo.processIdentifier,
            "displayCountAvailable": NSScreen.screens.count, "testedDisplays": 1, "displayID": descriptor.displayID,
            "scale": descriptor.scale, "fixtureFramePoints": NSStringFromRect(descriptor.frame),
            "writtenCropPoints": NSStringFromRect(descriptor.roi), "cropPixels": ["width": before.width, "height": before.height],
            "sourceBeforeState": sourceBefore, "sourceAfterState": sourceAfter, "parentAfterState": parentAfter,
            "beforeMetrics": beforeMetrics, "afterMetrics": afterMetrics,
            "captureMethodDiagnosticsWhileHelperActive": captureMethods,
            "comparison": compare(first, second, frame: frameInCrop, content: contentInCrop, scale: descriptor.scale,
                                  before: beforeMetrics, after: afterMetrics),
            "configurationDefaults": ["ignoreShadowsDisplay": configuration.ignoreShadowsDisplay,
                                      "ignoreGlobalClipDisplay": configuration.ignoreGlobalClipDisplay],
            "files": ["appearance-before.png", "appearance-after.png"], "helperEvidenceDirectory": sourceDirectory.path,
            "scope": "One real display, with only a generated titled window and flat backdrop owned by a separate helper of this signed app. After is the real coordinator's frozen background before selection/dimming. No input is injected; no unrelated desktop pixels are written.",
            "interpretation": "Diagnostic measurements, not a predeclared bug assertion. The source process's didResignActive/key/main events and helper-to-parent foreground transition distinguish a real cross-process focus change from the same-process control."
        ]
    }

    private static func readState(_ url: URL) throws -> [String: Any] {
        guard let state = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw failure("辅助进程状态文件无效。") }
        return state
    }

    private static func captureMethodDiagnostics(screen: NSScreen, descriptor: AppearanceSourceDescriptor,
        directory: URL, reference: Pixels, referenceMetrics: [String: Any], frameInCrop: CGRect,
        contentInCrop: CGRect, stateURL: URL) async throws -> [[String: Any]] {
        func requireHelperActive() throws {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == descriptor.pid else {
                throw failure("捕获方法对比期间辅助进程失去前台，不能把激活变化与 API 差异混为一谈。")
            }
        }
        try requireHelperActive()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == descriptor.displayID }) else {
            throw failure("捕获方法对比时显示器已断开。")
        }
        let excludedIDs = ScreenCaptureService.excludedCaptureWindowIDs(in: NSApp.windows)
        let excluded = content.windows.filter { excludedIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let filterInfo: [String: Any] = ["styleRawValue": filter.style.rawValue,
            "style": String(describing: filter.style), "pointPixelScale": filter.pointPixelScale,
            "contentRect": NSStringFromRect(filter.contentRect), "excludedWindowCount": excluded.count]
        var reports: [[String: Any]] = []
        func record(_ image: CGImage, name: String, method: String, configuration: [String: Any]) throws {
            try requireHelperActive()
            let cropped = try crop(image, globalRect: descriptor.roi, screen: screen)
            let pixels = try Pixels(cropped)
            guard pixels.width == reference.width, pixels.height == reference.height else {
                throw failure("捕获方法对比输出尺寸不一致。")
            }
            let measured = metrics(pixels, frame: frameInCrop, content: contentInCrop, scale: descriptor.scale)
            try save(cropped, to: directory.appendingPathComponent(name))
            reports.append(["method": method, "file": name, "filter": filterInfo,
                "configuration": configuration, "metrics": measured,
                "comparedWithProductionBefore": compare(reference, pixels, frame: frameInCrop, content: contentInCrop,
                    scale: descriptor.scale, before: referenceMetrics, after: measured),
                "sourceState": (try? readState(stateURL)) ?? [:],
                "frontmostPID": NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) } ?? -1,
                "helperStillFrontmost": NSWorkspace.shared.frontmostApplication?.processIdentifier == descriptor.pid,
                "imageWidth": image.width, "imageHeight": image.height])
        }

        let legacy = SCStreamConfiguration()
        legacy.width = Int(screen.frame.width * descriptor.scale); legacy.height = Int(screen.frame.height * descriptor.scale)
        legacy.showsCursor = false; legacy.captureDynamicRange = .SDR; legacy.colorSpaceName = CGColorSpace.sRGB
        legacy.ignoreShadowsDisplay = false; legacy.ignoreShadowsSingleWindow = false
        legacy.ignoreGlobalClipDisplay = false; legacy.ignoreGlobalClipSingleWindow = false
        try requireHelperActive()
        let legacyImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: legacy)
        try record(legacyImage, name: "appearance-legacy-explicit-framing.png", method: "captureImage + SCStreamConfiguration",
            configuration: ["ignoreShadowsDisplay": legacy.ignoreShadowsDisplay,
                "ignoreShadowsSingleWindow": legacy.ignoreShadowsSingleWindow,
                "ignoreGlobalClipDisplay": legacy.ignoreGlobalClipDisplay,
                "ignoreGlobalClipSingleWindow": legacy.ignoreGlobalClipSingleWindow,
                "captureDynamicRange": "SDR", "colorSpace": "sRGB"])

        if #available(macOS 26.0, *) {
            let modern = SCScreenshotConfiguration()
            modern.width = Int(screen.frame.width * descriptor.scale); modern.height = Int(screen.frame.height * descriptor.scale)
            modern.showsCursor = false; modern.ignoreShadows = false; modern.ignoreClipping = false
            modern.dynamicRange = .sdr; modern.displayIntent = .local
            // Keep fileURL nil: the framework must not write a full desktop.
            modern.fileURL = nil
            try requireHelperActive()
            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: modern)
            guard let image = output.sdrImage else { throw failure("新截图 API 未返回 SDR 图像。") }
            try record(image, name: "appearance-modern-explicit-framing.png", method: "captureScreenshot + SCScreenshotConfiguration",
                configuration: ["ignoreShadows": modern.ignoreShadows, "ignoreClipping": modern.ignoreClipping,
                    "dynamicRange": "sdr", "displayIntent": "local", "fileURL": NSNull(),
                    "colorSpace": "native display; measurement converted to sRGB"])
        } else {
            reports.append(["method": "captureScreenshot + SCScreenshotConfiguration", "status": "requires macOS 26.0",
                            "filter": filterInfo])
        }
        return reports
    }

    static func runSameProcess(directory: URL) async throws -> [String: Any] {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("没有可用显示器。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousKey = NSApp.keyWindow
        let preflight = CGPreflightScreenCaptureAccess()
        let available = screen.visibleFrame.insetBy(dx: 24, dy: 24)
        guard available.width >= 540, available.height >= 390 else { throw failure("显示器太小，无法容纳带平色背景的边框诊断窗口。") }

        let ordinary = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 180),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        ordinary.isReleasedWhenClosed = false; ordinary.title = "InkTray · 窗口边框诊断"
        ordinary.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        ordinary.hasShadow = true; ordinary.isOpaque = true
        ordinary.appearance = NSAppearance(named: .aqua)
        ordinary.backgroundColor = .white
        ordinary.contentView = AppearanceFixtureView(frame: CGRect(x: 0, y: 0, width: 320, height: 180),
                                                     color: NSColor(srgbRed: 0.16, green: 0.55, blue: 0.62, alpha: 1))
        ordinary.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        var frame = ordinary.frame
        frame.origin = CGPoint(x: floor(available.midX - frame.width / 2), y: floor(available.midY - frame.height / 2))
        ordinary.setFrame(frame, display: false)
        let roi = frame.insetBy(dx: -64, dy: -64)
        let backdropFrame = roi.insetBy(dx: -18, dy: -18)
        guard available.contains(backdropFrame) else { throw failure("边框诊断范围超出当前显示器。") }

        let backdrop = NSWindow(contentRect: backdropFrame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false; backdrop.title = "InkTray · 边框诊断平色背景"
        backdrop.level = .floating; backdrop.hasShadow = false; backdrop.isOpaque = true
        backdrop.backgroundColor = NSColor(srgbRed: 0.92, green: 0.92, blue: 0.92, alpha: 1)
        backdrop.contentView = AppearanceFixtureView(frame: CGRect(origin: .zero, size: backdropFrame.size), color: backdrop.backgroundColor)
        backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        var coordinator: CaptureCoordinator?
        defer {
            coordinator?.cancel()
            ordinary.orderOut(nil); backdrop.orderOut(nil)
            ordinary.close(); backdrop.close()
            if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) }
        }
        backdrop.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true); ordinary.makeKeyAndOrderFront(nil)
        ordinary.displayIfNeeded(); backdrop.displayIfNeeded(); ordinary.invalidateShadow()
        try await Task.sleep(for: .milliseconds(450))

        let beforeState = state(ordinary: ordinary, overlay: nil)
        let beforeScreen = try await ScreenCaptureService.capture(screen, showsCursor: false)
        let before = try crop(beforeScreen, globalRect: roi, screen: screen)
        let frameInCrop = pixelRect(frame, relativeTo: roi, scale: screen.backingScaleFactor)
        guard let content = ordinary.contentView else { throw failure("诊断窗口没有内容视图。") }
        let contentGlobal = ordinary.convertToScreen(content.convert(content.bounds, to: nil))
        let contentInCrop = pixelRect(contentGlobal.insetBy(dx: 24, dy: 24), relativeTo: roi, scale: screen.backingScaleFactor)
        let first = try Pixels(before)
        let beforeMetrics = metrics(first, frame: frameInCrop, content: contentInCrop, scale: screen.backingScaleFactor)
        try save(before, to: directory.appendingPathComponent("appearance-before.png"))

        var settings = UserSettings()
        settings.captureWindowDetection = false; settings.captureMagnifier = false; settings.captureInfo = false
        let session = CaptureCoordinator(settings: settings, initialDisplayID: ScreenCaptureService.screenID(screen))
        coordinator = session
        try await session.start()
        guard let selection = session.currentSelectionView, selection.isImageReady else { throw failure("截图浮层未获得真实桌面像素。") }
        let afterState = state(ordinary: ordinary, overlay: selection.window)
        let after = try crop(selection.image, globalRect: roi, screen: screen)
        let second = try Pixels(after)
        guard first.width == second.width, first.height == second.height else { throw failure("启动前后诊断图片尺寸不一致。") }
        let afterMetrics = metrics(second, frame: frameInCrop, content: contentInCrop, scale: screen.backingScaleFactor)
        try save(after, to: directory.appendingPathComponent("appearance-after.png"))

        let comparisons = compare(first, second, frame: frameInCrop, content: contentInCrop, scale: screen.backingScaleFactor,
                                  before: beforeMetrics, after: afterMetrics)
        let configuration = SCStreamConfiguration()
        return [
            "realScreenCaptureKit": true, "permissionPreflight": preflight,
            "displayCountAvailable": NSScreen.screens.count, "testedDisplays": 1,
            "displayID": ScreenCaptureService.screenID(screen), "scale": screen.backingScaleFactor,
            "fixtureFramePoints": NSStringFromRect(frame), "writtenCropPoints": NSStringFromRect(roi),
            "cropPixels": ["width": before.width, "height": before.height],
            "beforeState": beforeState, "afterState": afterState,
            "beforeMetrics": beforeMetrics, "afterMetrics": afterMetrics, "comparison": comparisons,
            "configurationDefaults": ["ignoreShadowsDisplay": configuration.ignoreShadowsDisplay,
                                      "ignoreGlobalClipDisplay": configuration.ignoreGlobalClipDisplay],
            "files": ["appearance-before.png", "appearance-after.png"],
            "scope": "One real display; this process's titled shadowed window over its own flat backdrop. The after image is the real coordinator's frozen background, before dimming and selection drawing. No unrelated desktop pixels are written.",
            "interpretation": "Diagnostic measurements only. Key-window transitions and image differences are recorded without asserting that the reported user bug was reproduced. A same-process fixture does not independently verify another application's activation behavior."
        ]
    }

    private static func state(ordinary: NSWindow?, overlay: NSWindow?) -> [String: Any] {
        ["applicationIsActive": NSApp.isActive, "ordinaryIsKey": ordinary?.isKeyWindow ?? false,
         "ordinaryIsMain": ordinary?.isMainWindow ?? false, "ordinaryVisible": ordinary?.isVisible ?? false,
         "ordinaryHasShadow": ordinary?.hasShadow ?? false, "overlayIsKey": overlay?.isKeyWindow ?? false]
    }

    private static func pixelRect(_ rect: CGRect, relativeTo roi: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: (rect.minX - roi.minX) * scale, y: (roi.maxY - rect.maxY) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    private static func crop(_ image: CGImage, globalRect: CGRect, screen: NSScreen) throws -> CGImage {
        let pixels = pixelRect(globalRect, relativeTo: screen.frame, scale: screen.backingScaleFactor).integral
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard bounds.contains(pixels), let result = image.cropping(to: pixels) else { throw failure("无法裁出完全位于自有背景内的诊断范围。") }
        return result
    }

    private enum Region: String, CaseIterable { case background, shadowRing, frameEdge, staticContent }
    private static func includes(_ point: CGPoint, region: Region, frame: CGRect, content: CGRect, scale: CGFloat) -> Bool {
        switch region {
        case .background:
            return frame.insetBy(dx: -62 * scale, dy: -62 * scale).contains(point) &&
                   !frame.insetBy(dx: -56 * scale, dy: -56 * scale).contains(point)
        case .shadowRing:
            return frame.insetBy(dx: -50 * scale, dy: -50 * scale).contains(point) &&
                   !frame.insetBy(dx: -4 * scale, dy: -4 * scale).contains(point)
        case .frameEdge:
            let band = 2 * scale, corner = 24 * scale
            let left = CGRect(x: frame.minX - band, y: frame.minY + corner, width: band * 2, height: frame.height - corner * 2)
            let right = left.offsetBy(dx: frame.width, dy: 0)
            let bottom = CGRect(x: frame.minX + corner, y: frame.maxY - band, width: frame.width - corner * 2, height: band * 2)
            return left.contains(point) || right.contains(point) || bottom.contains(point)
        case .staticContent: return content.contains(point)
        }
    }

    private static func metrics(_ image: Pixels, frame: CGRect, content: CGRect, scale: CGFloat) -> [String: Any] {
        var result: [String: Any] = [:]
        for region in Region.allCases {
            var count = 0, luma = 0.0, red = 0.0, green = 0.0, blue = 0.0
            for y in 0..<image.height { for x in 0..<image.width {
                guard includes(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5), region: region, frame: frame, content: content, scale: scale) else { continue }
                let index = (y * image.width + x) * 4
                red += Double(image.bytes[index]); green += Double(image.bytes[index + 1]); blue += Double(image.bytes[index + 2])
                luma += image.luma(index); count += 1
            } }
            let denominator = Double(max(1, count))
            result[region.rawValue] = ["pixelCount": count, "meanLuma": luma / denominator,
                                       "meanRGB": [red / denominator, green / denominator, blue / denominator]]
        }
        return result
    }

    private static func compare(_ first: Pixels, _ second: Pixels, frame: CGRect, content: CGRect, scale: CGFloat,
                                before: [String: Any], after: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for region in Region.allCases {
            var count = 0, absolute = 0.0, overTwo = 0
            for y in 0..<first.height { for x in 0..<first.width {
                guard includes(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5), region: region, frame: frame, content: content, scale: scale) else { continue }
                let index = (y * first.width + x) * 4
                let difference = abs(second.luma(index) - first.luma(index))
                absolute += difference; count += 1; if difference > 2 { overTwo += 1 }
            } }
            let denominator = Double(max(1, count))
            result[region.rawValue] = ["meanAbsoluteLumaDifference": absolute / denominator,
                                       "pixelsOverTwoLumaLevelsFraction": Double(overTwo) / denominator]
        }
        func mean(_ values: [String: Any], _ region: Region) -> Double {
            (values[region.rawValue] as? [String: Any])?["meanLuma"] as? Double ?? 0
        }
        let beforeContrast = mean(before, .background) - mean(before, .shadowRing)
        let afterContrast = mean(after, .background) - mean(after, .shadowRing)
        result["shadowDarkeningBefore"] = beforeContrast
        result["shadowDarkeningAfter"] = afterContrast
        result["shadowDarkeningAfterToBeforeRatio"] = abs(beforeContrast) > 0.05 ? afterContrast / beforeContrast : NSNull()
        result["frameEdgeMeanLumaChange"] = mean(after, .frameEdge) - mean(before, .frameEdge)
        return result
    }

    private struct Pixels {
        let width: Int, height: Int
        let bytes: [UInt8]
        init(_ image: CGImage) throws {
            width = image.width; height = image.height
            var data = [UInt8](repeating: 0, count: width * height * 4)
            guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw failure("无法分析边框诊断图片。")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            bytes = data
        }
        func luma(_ index: Int) -> Double {
            0.2126 * Double(bytes[index]) + 0.7152 * Double(bytes[index + 1]) + 0.0722 * Double(bytes[index + 2])
        }
    }

    private static func save(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure("无法保存边框诊断图片。") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failure("边框诊断图片写入失败。") }
    }
    nonisolated private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.capture-appearance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private struct AppearanceSourceDescriptor: Codable {
    let pid: Int32
    let displayID: CGDirectDisplayID
    let scale: CGFloat
    let screenFrame: CGRect
    let frame: CGRect
    let contentFrame: CGRect
    let roi: CGRect
    let backdropFrame: CGRect
}

/// Kept alive only in the dedicated helper process by sourceOwner above.
@MainActor private final class AppearanceSourceOwner {
    let directory: URL
    let ordinary: NSWindow
    let backdrop: NSWindow
    let descriptor: AppearanceSourceDescriptor
    private var readyTimer: Timer?
    private var observations: [NSObjectProtocol] = []
    private var activeSince: TimeInterval?
    private var sequence = 0
    private var didWriteReady = false

    init(directory: URL) throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw Self.failure("辅助进程没有可用显示器。") }
        let available = screen.visibleFrame.insetBy(dx: 24, dy: 24)
        guard available.width >= 540, available.height >= 390 else { throw Self.failure("辅助进程无法容纳边框诊断窗口。") }
        self.directory = directory
        ordinary = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 180),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        ordinary.isReleasedWhenClosed = false; ordinary.title = "InkTray · 跨进程边框诊断"
        ordinary.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        ordinary.hasShadow = true; ordinary.isOpaque = true
        ordinary.appearance = NSAppearance(named: .aqua); ordinary.backgroundColor = .white
        ordinary.contentView = AppearanceFixtureView(frame: CGRect(x: 0, y: 0, width: 320, height: 180),
                                                     color: NSColor(srgbRed: 0.16, green: 0.55, blue: 0.62, alpha: 1))
        ordinary.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        var frame = ordinary.frame
        frame.origin = CGPoint(x: floor(available.midX - frame.width / 2), y: floor(available.midY - frame.height / 2))
        ordinary.setFrame(frame, display: false)
        let roi = frame.insetBy(dx: -64, dy: -64)
        let backdropFrame = CommandLine.arguments.contains("--cursor-check-backdrop") ? available : roi.insetBy(dx: -18, dy: -18)
        guard available.contains(backdropFrame), let content = ordinary.contentView else { throw Self.failure("辅助进程诊断窗口超出显示器或缺少内容。") }
        backdrop = NSWindow(contentRect: backdropFrame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false; backdrop.title = "InkTray · 跨进程诊断平色背景"
        backdrop.level = .floating; backdrop.hasShadow = false; backdrop.isOpaque = true
        backdrop.backgroundColor = NSColor(srgbRed: 0.92, green: 0.92, blue: 0.92, alpha: 1)
        backdrop.contentView = AppearanceFixtureView(frame: CGRect(origin: .zero, size: backdropFrame.size), color: backdrop.backgroundColor)
        backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        descriptor = AppearanceSourceDescriptor(pid: ProcessInfo.processInfo.processIdentifier,
            displayID: ScreenCaptureService.screenID(screen), scale: screen.backingScaleFactor, screenFrame: screen.frame,
            frame: frame, contentFrame: ordinary.convertToScreen(content.convert(content.bounds, to: nil)), roi: roi, backdropFrame: backdropFrame)
    }

    func show() {
        let names: [Notification.Name] = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        for name in names {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let event = notification.name.rawValue
                Task { @MainActor in self?.writeState(event: event) }
            })
        }
        backdrop.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true); ordinary.makeKeyAndOrderFront(nil)
        ordinary.displayIfNeeded(); backdrop.displayIfNeeded(); ordinary.invalidateShadow()
        writeState(event: "source-windows-shown")
        readyTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkReady() }
        }
    }

    private func checkReady() {
        guard !didWriteReady else { return }
        let active = NSApp.isActive && ordinary.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == descriptor.pid
        guard active else { activeSince = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let activeSince else { self.activeSince = now; return }
        guard now - activeSince >= 0.45 else { return }
        do {
            writeState(event: "source-ready")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(descriptor).write(to: directory.appendingPathComponent("ready.json"), options: .atomic)
            didWriteReady = true; readyTimer?.invalidate(); readyTimer = nil
        } catch { fputs("Appearance source ready failed: \(error.localizedDescription)\n", stderr) }
    }

    private func writeState(event: String) {
        sequence += 1
        let state: [String: Any] = ["pid": descriptor.pid, "sequence": sequence, "event": event,
            "timestamp": Date().timeIntervalSince1970, "monotonicTime": ProcessInfo.processInfo.systemUptime,
            "applicationIsActive": NSApp.isActive, "ordinaryIsKey": ordinary.isKeyWindow,
            "ordinaryIsMain": ordinary.isMainWindow, "ordinaryVisible": ordinary.isVisible,
            "ordinaryHasShadow": ordinary.hasShadow,
            "frontmostPID": NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) } ?? -1]
        do {
            try JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        } catch { fputs("Appearance source state failed: \(error.localizedDescription)\n", stderr) }
    }

    deinit {
        readyTimer?.invalidate()
        observations.forEach(NotificationCenter.default.removeObserver)
    }
    nonisolated private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.capture-appearance-source", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

@MainActor private final class AppearanceFixtureView: NSView {
    let color: NSColor
    init(frame: CGRect, color: NSColor) { self.color = color; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}
