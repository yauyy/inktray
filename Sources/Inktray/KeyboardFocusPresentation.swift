import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

/// Track the input method once per window or popover; detached controls retain the system focus indicator.
struct KeyboardFocusPresentation: ViewModifier {
    /// Letter shortcuts such as A and L must not outline the first button in a panel.
    var navigationOnly = false
    @ViewState private var usesKeyboard = false

    func body(content: Content) -> some View {
        content.environment(\.keyboardInputSource, usesKeyboard)
            .background {
                WindowInputObserver(usesKeyboard: $usesKeyboard, navigationOnly: navigationOnly)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

private enum KeyboardInputSourceKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

private extension EnvironmentValues {
    var keyboardInputSource: Bool? {
        get { self[KeyboardInputSourceKey.self] }
        set { self[KeyboardInputSourceKey.self] = newValue }
    }
}

struct KeyboardFocusOutline: ViewModifier {
    @Environment(\.keyboardInputSource) private var usesKeyboard
    let focused: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if usesKeyboard == true && focused {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .inset(by: 2)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 1.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func appControlFocus(radius: CGFloat, focus: FocusState<Bool>.Binding? = nil) -> some View {
        modifier(AppControlFocus(radius: radius, externalFocus: focus))
    }
}

private struct AppControlFocus: ViewModifier {
    @Environment(\.keyboardInputSource) private var usesKeyboard
    let radius: CGFloat
    var externalFocus: FocusState<Bool>.Binding?
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let focus = externalFocus ?? $focused
        content.focused(focus)
            .focusEffectDisabled(usesKeyboard != nil)
            .modifier(KeyboardFocusOutline(focused: focus.wrappedValue, radius: radius))
    }
}

private struct WindowInputObserver: NSViewRepresentable {
    @Binding var usesKeyboard: Bool
    let navigationOnly: Bool

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.update = { event in
            let keyboard = event.type == .keyDown
            if keyboard && navigationOnly {
                // Tab, arrows, Space, Return and keypad Enter.
                guard [48, 123, 124, 125, 126, 49, 36, 76].contains(event.keyCode),
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return }
            }
            if usesKeyboard != keyboard { usesKeyboard = keyboard }
        }
    }

    final class Observer: NSView {
        var update: ((NSEvent) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self, weak window] event in
                if let window, event.window === window {
                    self?.update?(event)
                }
                return event
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
