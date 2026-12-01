import AppKit
import Carbon

/// A top-menu quit is explicit; the Dock's ordinary quit leaves the tray alive.
/// Consume the intent even when an unsaved recording subsequently cancels quit.
struct ApplicationQuitPolicy {
    private var explicitQuitRequested = false

    mutating func requestExplicitQuit() { explicitQuitRequested = true }

    mutating func consumeTerminationRequest(event: NSAppleEventDescriptor?) -> Bool {
        let explicit = explicitQuitRequested
        explicitQuitRequested = false
        return explicit || Self.isSystemTermination(event)
    }

    private static func isSystemTermination(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication),
              let reason = event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        // Preserve macOS logout, restart, shutdown and quit-all handling.
        return [kAEQuitAll, kAEShutDown, kAERestart, kAEReallyLogOut].contains(reason)
    }
}

@MainActor enum ApplicationBackgroundMode {
    static func shouldEnterAtLaunch(arguments: [String], event: NSAppleEventDescriptor?, loginItemEnabled: Bool = false) -> Bool {
        if arguments.contains("--background") { return true }
        // A login launch can arrive without an open-application event.
        guard let event else { return loginItemEnabled }
        guard event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    static func enter(windows: [NSWindow]) {
        windows.forEach { $0.orderOut(nil) }
        // Keep the status item, shortcuts, pins and active capture controls alive.
        // NSApp.hide would also hide those independent floating windows.
        NSApp.setActivationPolicy(.accessory)
    }

    static func restore() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }
}

/// AppKit can activate Inktray for a dialog on a nonactivating media panel.
/// Return focus before closing the panel so another workspace window is not raised.
@MainActor struct DialogFocus {
    private let previous = NSWorkspace.shared.frontmostApplication

    func restore() {
        guard let previous, !previous.isTerminated, !previous.isHidden,
              previous.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return }
        NSApp.yieldActivation(to: previous)
        previous.activate()
    }
}
