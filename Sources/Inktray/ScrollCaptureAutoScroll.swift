import AppKit
import ApplicationServices

/// Posts one bounded wheel movement only after the session has accepted a
/// stable frame. The session, rather than a free-running timer, owns pacing.
@MainActor final class ScrollCaptureAutoScroller {
    struct Target: Equatable {
        let windowID: CGWindowID
        let processID: pid_t
    }
    struct WheelCommand: Equatable {
        /// AppKit global coordinates. Setting a wheel event's target location
        /// does not move the physical pointer.
        let point: CGPoint
        let verticalPixels: Int32
        let horizontalPixels: Int32
    }
    enum StepResult: Equatable {
        case scrolled
        case waitingForPointer
        case waiting
        case permissionRequired
        case targetChanged
        case targetUnavailable
        case failed
    }
    struct Environment {
        var pointer: () -> CGPoint
        var permission: () -> Bool
        var isOverControls: (CGPoint) -> Bool
        var targetAtPoint: (CGPoint) -> Target?
        var post: (WheelCommand) -> Bool
        var uptime: () -> TimeInterval
    }

    private let region: CaptureMediaRegion
    private let environment: Environment
    private let target: Target?
    private var lastPostedAt: TimeInterval?
    private(set) var lastPostedDisplacement = 0
    private static let minimumInterval: TimeInterval = 0.4

    init(region: CaptureMediaRegion, environment: Environment? = nil) {
        self.region = region
        let environment = environment ?? Self.liveEnvironment
        self.environment = environment
        target = environment.targetAtPoint(CGPoint(x: region.rect.midX, y: region.rect.midY))
    }

    /// Read-only preflight. It never requests or changes an OS permission.
    var hasPermission: Bool { environment.permission() }
    var hasTarget: Bool { target != nil }

    /// direction +1 scrolls toward the page's bottom/right; -1 toward top/left.
    func step(axis: ScrollCaptureAxis, direction: Int = 1, activeRect: CGRect? = nil) -> StepResult {
        guard hasPermission else { return .permissionRequired }
        guard let target else { return .targetUnavailable }
        guard direction == 1 || direction == -1 else { return .failed }
        let area = activeRect.map { $0.intersection(region.rect) } ?? region.rect
        guard !area.isNull, !area.isEmpty, area.width.isFinite, area.height.isFinite else { return .targetUnavailable }
        let point = environment.pointer()
        guard point.x.isFinite, point.y.isFinite, area.contains(point), !environment.isOverControls(point) else { return .waitingForPointer }
        guard environment.targetAtPoint(point) == target else { return .targetChanged }
        let now = environment.uptime()
        guard now.isFinite else { return .failed }
        if let lastPostedAt, now - lastPostedAt < Self.minimumInterval { return .waiting }

        let span = axis == .vertical ? area.height : area.width
        // Ordinary areas move about 18% of one viewport. Very small areas use
        // less than 16 pt so the next image still has ample matching overlap.
        let points = Int32(max(1, min(140, min(span * 0.25, max(16, floor(span * 0.18))))))
        let delta = direction > 0 ? -points : points
        let command = WheelCommand(point: point, verticalPixels: axis == .vertical ? delta : 0,
                                   horizontalPixels: axis == .horizontal ? delta : 0)
        guard environment.post(command) else { return .failed }
        lastPostedAt = now
        lastPostedDisplacement = -Int(delta)
        return .scrolled
    }

    func resetInterval() { lastPostedAt = nil; lastPostedDisplacement = 0 }

    /// Called only by the explicit settings button. Register the request so
    /// this app appears in the OS list; the user still grants access manually.
    static func openAccessibilitySettings() {
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    private static var liveEnvironment: Environment {
        Environment(pointer: { NSEvent.mouseLocation }, permission: { CGPreflightPostEventAccess() },
                    isOverControls: { point in controlsContain(point) },
                    targetAtPoint: { point in windowTarget(at: point) },
                    post: { command in postWheel(command) },
                    uptime: { ProcessInfo.processInfo.systemUptime })
    }

    private static func isMediaSurface(_ window: NSWindow) -> Bool {
        var current: NSWindow? = window
        while let value = current {
            if value is CaptureWindow || value is MediaCapturePanel { return true }
            current = value.parent
        }
        return false
    }

    private static func controlsContain(_ point: CGPoint) -> Bool {
        NSApp.windows.contains { window in
            window.isVisible && !window.isMiniaturized && !window.ignoresMouseEvents &&
                isMediaSurface(window) && window.frame.contains(point)
        }
    }

    private static func windowTarget(at point: CGPoint) -> Target? {
        // Only IDs, PIDs, geometry and alpha are read; no window titles or text.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let ignored = Set(NSApp.windows.filter { isMediaSurface($0) }.compactMap {
            ScreenCaptureService.captureWindowID(for: $0.windowNumber)
        })
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let serverPoint = CGPoint(x: point.x, y: primaryTop - point.y)
        for window in windows {
            guard let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  !ignored.contains(id),
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(serverPoint) else { continue }
            // A menu, tooltip or another application's window appearing under
            // the pointer changes this identity and blocks the next movement.
            return Target(windowID: id, processID: pid)
        }
        return nil
    }

    private static func postWheel(_ command: WheelCommand) -> Bool {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: command.verticalPixels, wheel2: command.horizontalPixels, wheel3: 0) else { return false }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        event.location = CGPoint(x: command.point.x, y: primaryTop - command.point.y)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
        return true
    }
}
