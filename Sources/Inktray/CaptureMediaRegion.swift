import AppKit
import ScreenCaptureKit
import InktrayCore

/// Immutable ROI shared by live capture modes. Screen/rect use AppKit global
/// points; sourceRect is the display-local top-left rectangle expected by SCK.
struct CaptureMediaRegion: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let rect: CGRect
    let scale: CGFloat

    init(displayID: CGDirectDisplayID, screenFrame: CGRect, rect: CGRect, scale: CGFloat) {
        self.displayID = displayID; self.screenFrame = screenFrame; self.rect = rect; self.scale = scale
    }

    @MainActor init(globalFrame: CGRect) throws {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: globalFrame.midX, y: globalFrame.midY)) }) else {
            throw CoreError.message("所选显示器已断开，请重新选择范围。")
        }
        let clipped = globalFrame.intersection(screen.frame)
        guard !clipped.isNull, clipped.width * screen.backingScaleFactor >= 2,
              clipped.height * screen.backingScaleFactor >= 2 else { throw CoreError.message("请选择至少 2 × 2 像素的范围。") }
        self.init(displayID: ScreenCaptureService.screenID(screen), screenFrame: screen.frame, rect: clipped, scale: screen.backingScaleFactor)
    }

    var sourceRect: CGRect {
        CGRect(x: rect.minX - screenFrame.minX, y: screenFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    var pixelSize: CGSize { CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded()) }

    /// Long results can be much taller/wider than their original viewport.
    /// Keep their real aspect ratio while fitting the destination display.
    func resultFrame(pixelSize: CGSize, visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let natural = CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
        let fit = min(1, area.width / natural.width, area.height / natural.height)
        let size = CGSize(width: natural.width * fit, height: natural.height * fit)
        let rawX = min(max(area.minX, rect.minX), area.maxX - size.width)
        let rawY = min(max(area.minY, rect.maxY - size.height), area.maxY - size.height)
        let x = [rawX.rounded(), rawX.rounded(.down), rawX.rounded(.up)].first {
            $0 >= area.minX && $0 + size.width <= area.maxX
        } ?? rawX
        let y = [rawY.rounded(), rawY.rounded(.down), rawY.rounded(.up)].first {
            $0 >= area.minY && $0 + size.height <= area.maxY
        } ?? rawY
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    @MainActor var screen: NSScreen? { NSScreen.screens.first { ScreenCaptureService.screenID($0) == displayID } }
    @MainActor var geometryIsCurrent: Bool { screen.map { $0.frame == screenFrame && abs($0.backingScaleFactor - scale) < 0.001 } ?? false }
}

/// Marker for live-capture controls and outlines: never include these in pixels.
@MainActor class MediaCapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

extension ScreenCaptureService {
    static func mediaExcludedWindowIDs() -> Set<CGWindowID> {
        Set(NSApp.windows.compactMap { window in
            guard window is CaptureWindow || window is MediaCapturePanel || window.parent is MediaCapturePanel else { return nil }
            guard (window as? RecordingControlPanel)?.isPreviewSurface != true else { return nil }
            return captureWindowID(for: window.windowNumber)
        })
    }

    /// Exclude the application's transient controls, including menus/tooltips
    /// created after recording starts, while retaining its ordinary windows/pins.
    static func mediaContentFilter(display: SCDisplay, content: SCShareableContent,
                                   excludingWindowIDs: Set<CGWindowID> = []) -> SCContentFilter {
        let excluded = mediaExcludedWindowIDs().union(excludingWindowIDs)
        let ordinaryIDs = Set(NSApp.windows.compactMap { window -> CGWindowID? in
            let preview = (window as? RecordingControlPanel)?.isPreviewSurface == true
            guard !(window is CaptureWindow), !(window is MediaCapturePanel) || preview,
                  window is PinnedImagePanel || preview || window.styleMask.contains(.titled),
                  let id = captureWindowID(for: window.windowNumber), !excluded.contains(id) else { return nil }
            return id
        })
        if let application = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
            let ordinary = content.windows.filter { ordinaryIDs.contains($0.windowID) }
            return SCContentFilter(display: display, excludingApplications: [application], exceptingWindows: ordinary)
        }
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { excluded.contains($0.windowID) })
    }

    static func capture(region: CaptureMediaRegion, showsCursor: Bool = false) async throws -> CGImage {
        guard region.geometryIsCurrent else { throw CoreError.message("显示器或缩放已变化，请结束本次捕获后重新框选。") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw CoreError.message("所选显示器已断开，请重新选择。")
        }
        let filter = mediaContentFilter(display: display, content: content)
        let configuration = SCStreamConfiguration()
        preserveWindowFraming(configuration)
        configuration.sourceRect = region.sourceRect
        configuration.width = Int(region.pixelSize.width)
        configuration.height = Int(region.pixelSize.height)
        configuration.showsCursor = showsCursor
        configuration.captureDynamicRange = .SDR
        configuration.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
