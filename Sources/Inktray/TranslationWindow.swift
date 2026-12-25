import AppKit
import SwiftUI

@MainActor final class TranslationWindow: WorkspaceWindow {
    weak var dragArea: NSView?
    private var pointerOffset: CGPoint?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pointerOffset = nil
            if event.clickCount == 1, NSScreen.screens.count > 1, isMovable, attachedSheet == nil, !styleMask.contains(.fullScreen),
               let dragArea, dragArea.bounds.contains(dragArea.convert(event.locationInWindow, from: nil)) {
                let pointer = convertPoint(toScreen: event.locationInWindow)
                pointerOffset = CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
                makeKeyAndOrderFront(nil)
                return
            }
        case .leftMouseDragged:
            if let pointerOffset {
                // Both the anchor and the live pointer use global AppKit points, even across displays.
                let pointer = NSEvent.mouseLocation
                setFrameOrigin(CGPoint(x: pointer.x - pointerOffset.x, y: pointer.y - pointerOffset.y))
                return
            }
        case .leftMouseUp:
            if pointerOffset != nil {
                pointerOffset = nil
                return
            }
        default: break
        }
        super.sendEvent(event)
    }
}

struct TranslationWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragArea() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class DragArea: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? TranslationWindow)?.dragArea = self
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
