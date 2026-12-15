import AppKit
import SwiftUI

extension View {
    /// Use the button's layout bounds. Decorations, glass highlights and shadows
    /// may extend outside those bounds and must never enlarge the hit target.
    func onToolbarHover(_ action: @escaping (Bool) -> Void) -> some View {
        background {
            ToolbarHoverRegion(action: action)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct ToolbarHoverRegion: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> ToolbarHoverTarget { ToolbarHoverTarget() }

    func updateNSView(_ view: ToolbarHoverTarget, context: Context) {
        view.action = action
        view.enabled = context.environment.isEnabled
    }
}

/// AppKit can synthesize enter events when a toolbar appears or moves under a
/// stationary pointer. Only mouseMoved may start a hover. All other events can
/// only invalidate it. Tracking views never become responders or absorb clicks.
@MainActor final class ToolbarHoverTarget: NSView {
    private static weak var current: ToolbarHoverTarget?
    private var hoveredFrame: NSRect?
    private static let targets = NSHashTable<ToolbarHoverTarget>.weakObjects()
    private static var monitor: Any?
    private static let invalidations = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
        NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification]
    var action: (Bool) -> Void = { _ in }
    var enabled = true { didSet { if !enabled { clearAfterLayout() } } }
    var isHovered: Bool { hoveredFrame != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Without clipping, AppKit can report the entire hosting view as
        // visibleRect, even for a 32 pt button.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
            .mouseEnteredAndExited, .enabledDuringMouseDrag], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var hitRect: NSRect { bounds.intersection(visibleRect) }
    private var screenFrame: NSRect? { window?.convertToScreen(convert(hitRect, to: nil)) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clearAfterLayout()
        if let window {
            window.acceptsMouseMovedEvents = true
            Self.targets.add(self)
            if Self.monitor == nil {
                // One local monitor, including when a menu or a drag intercepts the exit event.
                Self.monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged,
                    .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { event in
                    Self.route(event)
                    return event
                }
            }
        } else {
            Self.targets.remove(self)
            if Self.targets.allObjects.isEmpty, let monitor = Self.monitor {
                NSEvent.removeMonitor(monitor)
                Self.monitor = nil
            }
        }
    }

    static func route(_ event: NSEvent) {
        if event.type == .keyDown {
            // Let a focused menu consume Return on its highlighted choice first.
            current?.clearAfterLayout()
            return
        }
        guard event.type == .mouseMoved, let window = event.window, NSEvent.pressedMouseButtons == 0 else {
            current?.clear()
            return
        }
        let point = event.locationInWindow
        func matches(_ target: ToolbarHoverTarget) -> Bool {
            target.window === window && target.enabled && !target.isHiddenOrHasHiddenAncestor &&
                target.hitRect.contains(target.convert(point, from: nil))
        }
        if let current, matches(current) { return }
        current?.clear()
        guard let target = targets.allObjects.first(where: matches) else { return }
        current = target
        target.hoveredFrame = target.screenFrame
        for name in invalidations {
            NotificationCenter.default.addObserver(target, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
        target.action(true)
    }

    override func mouseEntered(with event: NSEvent) {}
    override func mouseExited(with event: NSEvent) { clear() }
    override func viewDidHide() { super.viewDidHide(); clearAfterLayout() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if isHovered && hoveredFrame != screenFrame { clearAfterLayout() }
    }

    static func clear(in view: NSView) {
        if let current, current.isDescendant(of: view) { current.clear() }
    }

    /// Layout can invalidate a hit during a SwiftUI update. Remove tracking
    /// immediately and publish the change after the update has finished.
    private func clearAfterLayout() {
        guard isHovered else { return }
        stopTracking()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHovered else { return }
            self.action(false)
        }
    }

    @objc private func windowChanged(_ notification: Notification) { clearAfterLayout() }

    private func clear() {
        guard isHovered else { return }
        stopTracking()
        action(false)
    }

    private func stopTracking() {
        hoveredFrame = nil
        if Self.current === self { Self.current = nil }
        for name in Self.invalidations { NotificationCenter.default.removeObserver(self, name: name, object: nil) }
    }
}
