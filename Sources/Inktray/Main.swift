import AppKit
import SwiftUI
import Combine
import InktrayCore
import ServiceManagement

enum AppVersion {
    static var number: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.1" }
    static var displayName: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "InkTray" }
    static var isDevelopment: Bool { Bundle.main.bundleIdentifier == "app.inktray.desktop.development" }
}

@main struct InktrayApp {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == AppUpdateInstaller.helperArgument {
            let arguments = Array(CommandLine.arguments.dropFirst(2))
            Task { @MainActor in exit(await AppUpdateInstaller.complete(arguments: arguments)) }
            RunLoop.main.run()
            return
        }
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        if CommandLine.arguments.contains("--check-auto-scroll-access") {
            print(CGPreflightPostEventAccess() ? "granted" : "not-granted"); return
        }
        if CommandLine.arguments.contains("--self-test") { SelfCheck.run(); return }
        if let mode = CommandLine.arguments.first(where: { ["--verify-capture-history", "--verify-privacy-editing"].contains($0) }) {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { args.dropFirst($0 + 1).first }
                ?? NSTemporaryDirectory() + "inktray-" + UUID().uuidString
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    if mode == "--verify-capture-history" { try await CaptureHistoryChecks.run(output: directory) }
                    else { try await PrivacyEditingChecks.run(output: directory) }
                    print("\(mode) passed: \(path)"); exit(0)
                } catch { fputs("\(mode) failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-capture-translation-layout") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { args.dropFirst($0 + 1).first } ?? NSTemporaryDirectory() + "inktray-translation-layout"
            do {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                let cases = try CaptureTranslationLayoutChecks.run(directory: directory)
                try JSONSerialization.data(withJSONObject: ["cases": cases, "source": "generated fixture; no model requests"],
                                           options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                print("Capture translation layout check passed: \(path)")
            } catch { fputs("Capture translation layout check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--capture-appearance-source") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-appearance-source"
            do { try CaptureAppearanceChecks.runSource(directory: URL(fileURLWithPath: path, isDirectory: true)) }
            catch { fputs("Appearance source failed: \(error.localizedDescription)\n", stderr); exit(1) }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-capture-skins") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-capture-skins"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await CaptureSkinChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Capture skin UI check passed: \(path)"); exit(0)
                } catch { fputs("Capture skin UI check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-capture-appearance") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-capture-appearance"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    let report = try await CaptureAppearanceChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Capture appearance check passed: \(path)"); exit(0)
                } catch { fputs("Capture appearance check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-scroll-keyboard") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-scroll-keyboard"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await ScrollCaptureKeyboardChecks.run()
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Scroll keyboard check passed: \(path)"); exit(0)
                } catch { fputs("Scroll keyboard check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-scroll-capture") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-scroll-capture"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let geometry = try CaptureMediaChecks.run()
                    let engine = try await ScrollCaptureChecks.run(directory: directory.appendingPathComponent("engine"))
                    let driver = try ScrollCaptureAutoScrollChecks.run()
                    let session = try await ScrollCaptureSessionChecks.run(directory: directory.appendingPathComponent("session"))
                    let report: [String: Any] = ["geometryAndHandoff": geometry, "engine": engine, "autoScrollDriver": driver, "sessionAndLayout": session]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Scroll capture check passed: \(path)"); exit(0)
                } catch { fputs("Scroll capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-settings-controls") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-settings-controls-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await SettingsControlChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Settings control capture check passed: \(path)"); exit(0)
                } catch { fputs("Settings control capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-recording-toolbar") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-recording-toolbar-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await RecordingToolbarChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Recording toolbar capture check passed: \(path)"); exit(0)
                } catch { fputs("Recording toolbar capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-live-scroll") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-live-scroll-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await MediaLiveCaptureChecks.runLiveScroll(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Live scroll capture check passed: \(path)"); exit(0)
                } catch { fputs("Live scroll capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-live-media") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-live-media-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    let report = try await MediaLiveCaptureChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Live media capture check passed: \(path)"); exit(0)
                } catch { fputs("Live media capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-media-capture") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-media-capture-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let geometry = try CaptureMediaChecks.run()
                    let scroll = try await ScrollCaptureChecks.run(directory: directory.appendingPathComponent("scroll"))
                    let autoScroll = try ScrollCaptureAutoScrollChecks.run()
                    let recording = try await RecordingPipelineChecks.run(directory: directory.appendingPathComponent("recording"))
                    let report: [String: Any] = ["geometryAndHandoff": geometry, "scrollStitching": scroll, "autoScrollDriver": autoScroll, "recordingEncoder": recording,
                                               "realCapture": "not executed by generated fixtures"]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Media capture check passed: \(path)"); exit(0)
                } catch { fputs("Media capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-translation-reading") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-translation-reading-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await TranslationReadingChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Translation reading check passed: \(path)"); exit(0)
                } catch { fputs("Translation reading check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-model-catalog") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-model-catalog-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await LocalModelCatalogChecks.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Model catalog check passed: \(path)"); exit(0)
                } catch { fputs("Model catalog check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-capture-refresh") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of:"--output").flatMap { $0+1 < args.count ? args[$0+1] : nil } ?? NSTemporaryDirectory()+"inktray-refresh-check"
            Task { @MainActor in
                do {
                    let report = try await CaptureReviewChecks.refresh()
                    let directory = URL(fileURLWithPath:path,isDirectory:true)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("report.json"))
                    print("Capture refresh check passed: \(path)"); exit(0)
                } catch { fputs("Capture refresh check failed: \(error.localizedDescription)\n",stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-pin-capture") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-real-pin-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await RealPinCaptureCheck.run(directory: directory)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Real pin capture check passed: \(path)")
                    exit(0)
                } catch { fputs("Real pin capture check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--verify-window-detection") {
            let args = CommandLine.arguments
            let path = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? NSTemporaryDirectory() + "inktray-window-detection-check"
            Task { @MainActor in
                do {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let report = try await CaptureWindowDetectionChecks.verifyReal()
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
                    print("Window detection check passed: \(path)"); exit(0)
                } catch { fputs("Window detection check failed: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            app.run(); return
        }
        let delegate = AppDelegate(); app.delegate = delegate; app.run(); withExtendedLifetime(delegate) {}
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let model = AppModel()
    private var translationWindow: WorkspaceWindow!
    private var preferencesWindow: WorkspaceWindow!
    private var editorWindow: WorkspaceWindow!
    private var historyWindow: WorkspaceWindow?
    private var statusItem: NSStatusItem!
    private var shortcuts: GlobalShortcuts { model.shortcuts }
    private let transientFeedback = TransientFeedback()
    private let screenCapturePermissionGuide = ScreenCapturePermissionGuide()
    private var editorObservation: AnyCancellable?
    private var captureObservation: AnyCancellable?
    private let pins = PinnedImageStore()
    private var quitPolicy = ApplicationQuitPolicy()
    private var pendingScreenCaptureRestart = false
    private var pendingUpdate: PreparedAppUpdate?
    private var updateExitSignal: FileHandle?
    private var lastExternalApplication: NSRunningApplication?
    private var translationReturnFocus: DialogFocus?
    private var pendingTranslationReturnFocus: DialogFocus?
    private var workspaceActivationObserver: NSObjectProtocol?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApplication = frontmost
        }
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.lastExternalApplication = app }
        }
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        let startsInBackground = ApplicationBackgroundMode.shouldEnterAtLaunch(
            arguments: CommandLine.arguments, event: launchEvent,
            loginItemEnabled: launchEvent == nil && SMAppService.mainApp.status == .enabled
        )
        translationWindow = makeWindow(title:"InkTray",size:CGSize(width:740,height:465),minimum:CGSize(width:620,height:420),type:TranslationWindow.self)
        translationWindow.styleMask.insert(.fullSizeContentView); translationWindow.titleVisibility = .hidden
        translationWindow.contentView = NSHostingView(rootView:TranslationView(model:model).tint(AppStyle.accent).ignoresSafeArea())
        preferencesWindow = makeWindow(title:"InkTray 设置",size:CGSize(width:920,height:680),minimum:CGSize(width:850,height:600))
        PreferencesView.install(in: preferencesWindow, model: model)
        editorWindow = makeWindow(title:"InkTray · 图片编辑",size:CGSize(width:1120,height:760),minimum:CGSize(width:900,height:600))
        editorWindow.acceptsMouseMovedEvents = true
        editorObservation = model.$document.sink { [weak self] document in
            guard let self, let document else { return }; editorWindow.contentView = NSHostingView(rootView:EditorView(model:model,document:document).tint(AppStyle.accent))
        }
        pins.updateAppearance(model.settings.pinAppearance)
        pins.shouldConfirmClose = { [weak model] in model?.settings.confirmBeforeClosingPins ?? true }
        pins.disableCloseConfirmation = { [weak model] in model?.disablePinCloseConfirmation() }
        pins.onOpenSettings = { [weak self] screen in self?.model.openSettings(.pin, on: screen) }
        model.pinImage = { [weak self] image, frame in self?.pins.pin(image, at: frame) }
        pins.onRecognize = { [weak self] image, translate in
            guard let self else { return }
            guard !model.isBusy, !model.isCapturing, !model.mediaActive else { NSSound.beep(); return }
            if !translate {
                model.recognizeScreenshot(ImageDocument(image: image))
                return
            }
            model.setDocument(ImageDocument(image: image), navigate: false)
            model.page = .translation; model.showSourceImage = true; show()
            model.recognize(thenTranslate: true)
        }
        model.onTransientFeedback = { [weak self] message in self?.transientFeedback.show(message) }
        model.onNavigate = { [weak self] in self?.show() }
        model.showCaptureHistory = { [weak self] in self?.showCaptureHistory() }
        model.showWindow = { [weak self] in self?.show() }
        model.showSettingsWindow = { [weak self] screen in self?.showSettings(on: screen) }
        model.onScreenCaptureRestartRequested = { [weak self] in self?.restartForScreenCapturePermission() }
        screenCapturePermissionGuide.onRestart = { [weak self] in self?.restartForScreenCapturePermission() }
        model.setScreenCapturePermissionGuideVisible = { [weak self] visible in
            guard let self else { return }
            if visible { screenCapturePermissionGuide.show() }
            else { screenCapturePermissionGuide.close() }
        }
        model.onCaptureFailure = { [weak self] message, permissionIssue in
            if permissionIssue, AppVersion.isDevelopment {
                self?.transientFeedback.show(ScreenCapturePermission.accessFailureTitle)
                return
            }
            let alert = NSAlert()
            alert.messageText = permissionIssue ? ScreenCapturePermission.accessFailureTitle : "截图失败"
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.addButton(withTitle: "知道了")
            if permissionIssue {
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "重启当前版本")
            }
            let focus = DialogFocus()
            let response = alert.runModal()
            focus.restore()
            if response == .alertSecondButtonReturn { self?.model.openScreenCaptureSettings() }
            if permissionIssue, response == .alertThirdButtonReturn { self?.restartForScreenCapturePermission() }
        }
        model.onPinChanged = { [weak self] flag in self?.translationWindow.level = flag ? .floating : .normal }
        model.updates.installationBlocker = { [weak self] in self?.updateBlocker() }
        model.updates.restartToInstall = { [weak self] update in
            guard let self else { throw CoreError.message("InkTray 无法准备重启，请重试。") }
            self.pendingUpdate = update
            NSApp.terminate(nil)
        }
        model.onSettingsChanged = { [weak self] in
            guard let self else { return }
            self.applyAppearance(); self.pins.updateAppearance(self.model.settings.pinAppearance)
        }
        makeMenus(); applyAppearance()
        let updateLaunch = CommandLine.arguments.contains(AppUpdateInstaller.updatedArgument)
            || CommandLine.arguments.contains(AppUpdateInstaller.failedArgument)
        model.updates.monitor.start(afterUpdate: updateLaunch)
        shortcuts.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .capture: model.captureRegion(preserving: shortcuts.trackingMenu)
            case .captureHistory: showCaptureHistory()
            case .clearRecordingAnnotations: model.recordingController?.clearAnnotations()
            case .translation:
                captureTranslationReturnFocus()
                if NSApp.isHidden { NSApp.unhideWithoutActivation() }
                if translationWindow.isMiniaturized { translationWindow.deminiaturize(nil) }
                translate()
                // Raise over other floating windows without toggling the user's pin.
                if translationWindow.attachedSheet == nil {
                    translationWindow.level = .floating
                    translationWindow.orderFrontRegardless()
                }
            case .captureOCR: captureOCR()
            case .captureTranslation: captureTranslation()
            case .display: displayCapture()
            case .screenColor: pickScreenColor()
            }
        }
        shortcuts.onFailure = { [weak self] message in self?.model.shortcutFailure = true; self?.model.shortcutMessage = message }
        shortcuts.install()
        let shortcutFailures = shortcuts.applyBestEffort(model.settings.shortcuts)
        if shortcutFailures.isEmpty {
            model.hotkeyStatus = "已注册的快捷键可在其他应用中使用。"
        } else {
            let summary = shortcutFailures.joined(separator: "；")
            model.hotkeyStatus = summary; model.shortcutFailure = true; model.shortcutMessage = summary
        }
        if CommandLine.arguments.contains(AppUpdateInstaller.updatedArgument) {
            model.updates.installationCompleted()
            model.openSettings(.about)
        } else if CommandLine.arguments.contains(AppUpdateInstaller.failedArgument) {
            model.updates.installationFailed(AppUpdateInstaller.failureMessage(in: CommandLine.arguments))
            model.openSettings(.about)
        } else if startsInBackground {
            ApplicationBackgroundMode.enter(windows: [translationWindow, preferencesWindow, editorWindow, historyWindow].compactMap { $0 })
        } else {
            show()
        }
        captureObservation = model.$isCapturing.combineLatest(model.$settings, model.$mediaActive)
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak model] _ in model?.preloadCapture() }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(1500))
            SystemOCR.warmUp()
        }
    }
    private func makeWindow(title: String, size: CGSize, minimum: CGSize, type: WorkspaceWindow.Type = WorkspaceWindow.self) -> WorkspaceWindow {
        let w = type.init(contentRect:CGRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        w.title = title; w.minSize = minimum; w.center(); w.delegate = self; w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true; w.backgroundColor = .windowBackgroundColor
        return w
    }
    private func applyAppearance() {
        let appearance = model.settings.appearance == "dark" ? NSAppearance(named:.darkAqua) : model.settings.appearance == "light" ? NSAppearance(named:.aqua) : nil
        for window in [translationWindow, preferencesWindow, editorWindow, historyWindow].compactMap({ $0 }) where window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !model.isCapturing, !model.mediaActive else { return false }
        translate(); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let restartAfterExit = pendingScreenCaptureRestart
        pendingScreenCaptureRestart = false
        if let update = pendingUpdate {
            pendingUpdate = nil
            do {
                if let message = updateBlocker() { throw CoreError.message(message) }
                let signal = try update.startHelper()
                try signal.write(contentsOf: Data([1]))
                updateExitSignal = signal
                return .terminateNow
            } catch {
                update.discard()
                model.updates.installationFailed(error.localizedDescription)
                return .terminateCancel
            }
        }
        guard quitPolicy.consumeTerminationRequest(event: NSAppleEventManager.shared().currentAppleEvent) else {
            model.speech.stop()
            ApplicationBackgroundMode.enter(windows: [translationWindow, preferencesWindow, editorWindow, historyWindow].compactMap { $0 })
            return .terminateCancel
        }
        if let recording = model.recordingController {
            if recording.isExporting { recording.focus(); return .terminateCancel }
            if recording.countdownRemaining == nil, recording.hasActiveRecording {
                recording.focus()
                recording.requestStop()
                return .terminateCancel
            }
            if recording.hasUnsavedArtifact {
                recording.focus()
                recording.closeSafely()
                if model.recordingController === recording { return .terminateCancel }
            } else {
                recording.closeForApplicationTermination()
            }
        }
        if model.mediaActive { model.focusMediaCapture(); return .terminateCancel }
        while let recording = model.pinnedRecordingRequiringAttention {
            recording.focus(); recording.closeSafely()
            if model.pinnedRecordingRequiringAttention === recording { return .terminateCancel }
        }
        func readyToQuit() -> Bool {
            guard restartAfterExit else { return true }
            do {
                try ApplicationRelaunch.scheduleAfterExit(bundleURL: Bundle.main.bundleURL)
                return true
            } catch {
                self.model.error = "未能自动重启。请从录屏权限助手显示的位置重新打开 InkTray。"
                return false
            }
        }
        let save = ImageExport.pendingSave
        if save != nil || model.captureHistory.mutation != nil {
            Task {
                let saved = await save?.value ?? true
                // The save callback may have just enqueued a history write.
                // Wait for it, without waiting for the separate OCR indexer.
                await model.captureHistory.mutation?.value
                sender.reply(toApplicationShouldTerminate: saved && ImageExport.pendingSave == nil && readyToQuit())
            }
            return .terminateLater
        }
        return readyToQuit() ? .terminateNow : .terminateCancel
    }
    private func updateBlocker() -> String? {
        if model.isCapturing || model.mediaActive || model.isBusy || model.pinnedRecordingRequiringAttention != nil ||
            ImageExport.pendingSave != nil || model.captureHistory.mutation != nil {
            return "请先完成截图、录屏或正在运行的任务，再安装更新。"
        }
        if editorWindow?.isVisible == true && (model.document?.revision ?? 0) > 0 {
            return "请保存正在编辑的图片并关闭编辑窗口，再安装更新。"
        }
        return nil
    }
    func applicationWillBecomeActive(_ notification: Notification) {
        guard translationReturnFocus == nil, let lastExternalApplication else { return }
        let focus = DialogFocus(previous: lastExternalApplication)
        if focus.hasExternalTarget { pendingTranslationReturnFocus = focus }
    }
    func applicationDidResignActive(_ notification: Notification) {
        translationReturnFocus = nil
        pendingTranslationReturnFocus = nil
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === translationWindow {
            if let pending = pendingTranslationReturnFocus {
                translationReturnFocus = pending
                pendingTranslationReturnFocus = nil
            }
        } else if window === preferencesWindow || window === editorWindow || window === historyWindow {
            translationReturnFocus = nil
            pendingTranslationReturnFocus = nil
        }
    }
    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === translationWindow, !model.translationPinned {
            translationWindow.level = .normal
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === translationWindow { model.speech.stop() }
        let ordinaryWindows = [translationWindow, preferencesWindow, editorWindow, historyWindow].compactMap { $0 }
        let returnFocus = sender === translationWindow ? translationReturnFocus : nil
        if sender === translationWindow {
            translationReturnFocus = nil
            pendingTranslationReturnFocus = nil
        }
        if let returnFocus, returnFocus.hasExternalTarget {
            ApplicationBackgroundMode.orderOutWithoutPromoting(sender, otherWindows: ordinaryWindows, returningFocus: returnFocus)
        } else {
            sender.orderOut(nil)
        }
        if sender === historyWindow { sender.contentView = nil }
        if !ordinaryWindows.contains(where: \.isVisible) {
            ApplicationBackgroundMode.enter(windows: [])
        }
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivationObserver)
            self.workspaceActivationObserver = nil
        }
        model.speech.stop(); model.flushAnnotationDefaults(); shortcuts.stop(); pins.closeAll(); model.closePinnedRecordings()
    }
    @objc func quitApplication() {
        // terminateLater runs a nested event loop. Enter it outside any
        // main-queue callback so a pending save can resume on the main actor.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                self?.quitPolicy.requestExplicitQuit()
                NSApp.terminate(nil)
            }
        }
    }
    private func restartForScreenCapturePermission() {
        pendingScreenCaptureRestart = true
        quitApplication()
    }
    private func captureTranslationReturnFocus() {
        let focus = DialogFocus()
        if focus.hasExternalTarget {
            translationReturnFocus = focus
            pendingTranslationReturnFocus = nil
        }
    }
    @objc func show() {
        if model.page == .settings {
            showSettings(on: nil)
            return
        }
        let window = model.page == .image ? editorWindow : translationWindow
        if window === translationWindow { captureTranslationReturnFocus() }
        ApplicationBackgroundMode.restore()
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
    }

    private var pointerScreen: NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func settingsMenuScreen(_ sender: NSMenuItem) -> NSScreen? {
        if sender.menu === statusItem.menu { return pointerScreen }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp: return pointerScreen
        default: return nil
        }
    }

    private func showSettings(on requestedScreen: NSScreen?) {
        let source = [NSApp.currentEvent?.window, NSApp.keyWindow, NSApp.mainWindow]
            .compactMap { $0 }.first { $0.isVisible && ($0 === preferencesWindow || $0 === translationWindow || $0 === editorWindow || $0 === historyWindow) }
        let screen = requestedScreen ?? source?.screen ?? pointerScreen ?? NSScreen.main
        if let screen, preferencesWindow.screen?.frame != screen.frame {
            let visible = screen.visibleFrame
            let minimum = preferencesWindow.minSize
            let current = preferencesWindow.frame.size
            let width = min(current.width, max(minimum.width, visible.width))
            let height = min(current.height, max(minimum.height, visible.height))
            let frame = CGRect(x: visible.midX - width / 2, y: min(visible.midY - height / 2, visible.maxY - height),
                               width: width, height: height)
            preferencesWindow.setFrame(frame, display: false)
        }
        ApplicationBackgroundMode.restore()
        preferencesWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func showCaptureHistory() {
        guard !model.isCapturing, !model.mediaActive else { NSSound.beep(); return }
        if historyWindow == nil {
            let window = makeWindow(title: "InkTray · 截图历史", size: CGSize(width: 820, height: 520),
                                    minimum: CGSize(width: 660, height: 440))
            CaptureHistoryView.install(in: window, model: model)
            historyWindow = window
            applyAppearance()
        }
        guard let window = historyWindow else { return }
        if !window.isVisible {
            CaptureHistoryView.install(in: window, model: model)
        }
        if let screen = pointerScreen, window.screen != screen {
            let frame = screen.visibleFrame
            window.setFrameOrigin(CGPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        }
        ApplicationBackgroundMode.restore()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func capture() { model.captureRegion() }
    @objc func captureOCR() { model.captureRegion(intent:.ocr) }
    @objc func captureTranslation() { model.captureRegion(intent:.translate) }
    @objc func displayCapture() { model.captureDisplay() }
    @objc func scrollCapture() { model.captureRegion(intent: .scrollCapture) }
    @objc func videoCapture() { model.captureRegion(intent: .recording) }
    @objc func pickScreenColor() { model.pickScreenColor() }
    @objc func stopRecording() { model.stopRecording() }
    @objc func pauseRecording() { model.pauseOrResumeRecording() }
    @objc func translate() { model.page = .translation; show() }
    @objc func openImage() {
        let workspaceVisible = [translationWindow, preferencesWindow, editorWindow, historyWindow].contains { $0?.isVisible == true }
        if model.openImage(showFailure: !workspaceVisible) { show() }
    }
    @objc func saveImage() {
        if let recording = model.recordingPreview(for: NSApp.keyWindow) { recording.saveArtifact() }
        else if let panel = NSApp.keyWindow as? PinnedImagePanel { panel.pin?.saveImage() }
        else { model.saveImage() }
    }
    @objc func settings(_ sender: NSMenuItem) {
        model.openSettings(model.mediaActive ? model.settingsSection : .general, on: settingsMenuScreen(sender))
    }
    @objc private func checkForUpdates(_ sender: NSMenuItem) {
        model.openSettings(.about, on: settingsMenuScreen(sender))
        model.updates.showFromMenu()
    }
    @objc func undoImage() { model.document?.undo() }
    @objc func redoImage() { model.document?.redo() }
    private func makeMenus() {
        let main = NSMenu(), appMenu = NSMenu(), appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)
        appMenu.addItem(item("关于 InkTray",action:#selector(about(_:)),key:"")); appMenu.addItem(.separator()); appMenu.addItem(item("设置",action:#selector(settings(_:)),key:",")); appMenu.addItem(.separator()); appMenu.addItem(item("退出 InkTray",action:#selector(quitApplication),key:"q"))
        let file = NSMenu(title:"文件"), fileItem = NSMenuItem(title:"文件",action:nil,keyEquivalent:""); fileItem.submenu = file; main.addItem(fileItem)
        file.addItem(item("截图",action:#selector(capture),key:"")); file.addItem(item("截图取字",action:#selector(captureOCR),key:"")); file.addItem(item("截图翻译",action:#selector(captureTranslation),key:"")); file.addItem(item("文字翻译",action:#selector(translate),key:"")); file.addItem(item("打开图片",action:#selector(openImage),key:"o")); file.addItem(item("保存图片",action:#selector(saveImage),key:"s"))
        file.insertItem(item("长截图", action:#selector(scrollCapture), key:""), at:3)
        file.insertItem(item("视频录制", action:#selector(videoCapture), key:""), at:4)
        file.insertItem(item(ShortcutAction.screenColor.title, action:#selector(pickScreenColor), key:""), at:5)
        file.addItem(.separator())
        file.addItem(item("暂停录制", action:#selector(pauseRecording), key:""))
        file.addItem(item("结束录制并预览", action:#selector(stopRecording), key:""))
        file.addItem(item("截图历史", action: #selector(showCaptureHistory), key: ""))
        file.delegate = self
        let edit = NSMenu(title:"编辑"), editItem = NSMenuItem(title:"编辑",action:nil,keyEquivalent:""); editItem.submenu = edit; main.addItem(editItem)
        for (title,selector,key) in [("撤销",#selector(CanvasView.undo(_:)),"z"),("重做",#selector(CanvasView.redo(_:)),"Z"),("剪切",#selector(NSText.cut(_:)),"x"),("复制",#selector(NSText.copy(_:)),"c"),("粘贴",#selector(NSText.paste(_:)),"v"),("全选",#selector(NSText.selectAll(_:)),"a")] { edit.addItem(NSMenuItem(title:title,action:selector,keyEquivalent:key)) }
        NSApp.mainMenu = main
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = InterfaceIcons.statusItemImage()
        statusItem.button?.toolTip = AppVersion.displayName
        statusItem.button?.setAccessibilityLabel(AppVersion.displayName)
        let tray = NSMenu()
        tray.addItem(item("截图",action:#selector(capture),key:""))
        tray.addItem(item("截图取字",action:#selector(captureOCR),key:""))
        tray.addItem(item("截图翻译",action:#selector(captureTranslation),key:""))
        tray.addItem(.separator())
        tray.addItem(item(ShortcutAction.screenColor.title,action:#selector(pickScreenColor),key:""))
        tray.addItem(item("文字翻译",action:#selector(translate),key:""))
        tray.addItem(item("截图历史", action: #selector(showCaptureHistory), key: ""))
        tray.addItem(item("打开图片",action:#selector(openImage),key:""))
        tray.addItem(item("设置",action:#selector(settings(_:)),key:""))
        tray.addItem(item("检查更新",action:#selector(checkForUpdates(_:)),key:""))
        tray.addItem(.separator())
        tray.addItem(item("退出",action:#selector(quitApplication),key:""))
        tray.delegate = self; statusItem.menu = tray
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let recording = model.recordingController
        let state = recording?.session.state
        for entry in menu.items {
            if entry.action == #selector(checkForUpdates(_:)) {
                entry.title = model.updates.monitor.menuVersion.map { "发现新版本 " + $0 } ?? "检查更新"
            } else if entry.action == #selector(pauseRecording) {
                entry.title = state == .paused ? "继续录制" : "暂停录制"
                entry.isEnabled = state == .recording || state == .paused
            } else if entry.action == #selector(stopRecording) {
                entry.title = recording?.countdownRemaining != nil ? "取消倒计时" : "结束录制并预览"
                entry.isEnabled = recording?.countdownRemaining != nil || state == .recording || state == .paused
            } else if entry.action == #selector(saveImage) {
                entry.title = model.recordingPreview(for: NSApp.keyWindow) != nil ? "保存录制" : "保存图片"
            }
        }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(pickScreenColor) { return model.canPickScreenColor }
        if menuItem.action == #selector(pauseRecording) || menuItem.action == #selector(stopRecording) {
            let recording = model.recordingController
            if menuItem.action == #selector(stopRecording), recording?.countdownRemaining != nil { return true }
            let state = recording?.session.state
            return state == .recording || state == .paused
        }
        return true
    }
    @objc private func about(_ sender: NSMenuItem) {
        model.openSettings(.about, on: settingsMenuScreen(sender))
    }
    private func item(_ title: String, action: Selector, key: String) -> NSMenuItem { let item = NSMenuItem(title:title,action:action,keyEquivalent:key); item.target = self; return item }
}
