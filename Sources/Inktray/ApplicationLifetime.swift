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

@MainActor enum ApplicationRelaunch {
    static func scheduleAfterExit(bundleURL: URL) throws {
        let application = bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        guard application.isFileURL, application.pathExtension.lowercased() == "app",
              try application.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NSError(domain: "Inktray.ApplicationRelaunch", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法定位当前 InkTray 应用。"])
        }

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", relaunchScript, "inktray-relaunch",
                            String(ProcessInfo.processInfo.processIdentifier), application.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    // A child is reparented when its original parent exits. Checking that relationship avoids
    // treating an unrelated process with a reused PID as the app we are waiting for.
    private static let relaunchScript = """
    set -eu
    parent_pid=$1
    application_path=$2
    attempts=0
    while [ "$attempts" -lt 150 ]; do
        current_parent=$(/bin/ps -p "$$" -o ppid=)
        if [ "$current_parent" -ne "$parent_pid" ]; then
            exec /usr/bin/open -n -a "$application_path"
        fi
        attempts=$((attempts + 1))
        /bin/sleep 0.1
    done
    exit 1
    """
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

    static func orderOutWithoutPromoting(_ window: NSWindow, otherWindows: [WorkspaceWindow], returningFocus focus: DialogFocus) {
        let suppressed = otherWindows.filter { $0 !== window }
        suppressed.forEach { $0.suppressesAutomaticFocus = true }
        defer { suppressed.forEach { $0.suppressesAutomaticFocus = false } }
        window.orderOut(nil)
        focus.restore()
    }
}

/// Prevents AppKit from promoting another background workspace window when a
/// transient window closes back to the caller's application.
@MainActor class WorkspaceWindow: NSWindow {
    var suppressesAutomaticFocus = false
    required override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                           backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
    }
    override var canBecomeKey: Bool { !suppressesAutomaticFocus && super.canBecomeKey }
    override var canBecomeMain: Bool { !suppressesAutomaticFocus && super.canBecomeMain }
}

/// AppKit can activate InkTray for a dialog on a nonactivating media panel.
/// Return focus before closing the panel so another workspace window is not raised.
@MainActor struct DialogFocus {
    private let previous: NSRunningApplication?

    init(previous: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) {
        self.previous = previous
    }

    var hasExternalTarget: Bool {
        guard let previous, !previous.isTerminated, !previous.isHidden else { return false }
        return previous.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }

    @discardableResult func restore() -> Bool {
        guard hasExternalTarget, let previous,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return false }
        NSApp.yieldActivation(to: previous)
        return previous.activate()
    }
}
