import AppKit
import Carbon
import SwiftUI
import InktrayCore

enum ShortcutAction: String, CaseIterable, Identifiable {
    case capture, translation, captureOCR, captureTranslation, display, screenColor, captureHistory, clearRecordingAnnotations
    var id: String { rawValue }
    var number: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }
    var title: String { switch self { case .capture: "截图"; case .translation: "文字翻译"; case .captureOCR: "截图取字"; case .captureTranslation: "截图翻译"; case .display: "显示器截图"; case .screenColor: "屏幕取色"; case .captureHistory: "截图历史"; case .clearRecordingAnnotations: "录屏清空标注" } }
    var detail: String { switch self { case .capture: "框选后直接标注、复制或保存"; case .translation: "唤出独立翻译窗口"; case .captureOCR: "识别截图文字并复制到剪贴板"; case .captureTranslation: "框选完成后识别并翻译"; case .display: "截取鼠标所在显示器"; case .screenColor: "点击屏幕上的颜色并复制色值"; case .captureHistory: "打开历史并搜索截图中的文字"; case .clearRecordingAnnotations: "仅录制或暂停时生效，保留遮挡和编号进度" } }
}
struct ShortcutBinding: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String
    var display: String {
        (modifiers & UInt32(controlKey) != 0 ? "⌃" : "") + (modifiers & UInt32(optionKey) != 0 ? "⌥" : "") + (modifiers & UInt32(shiftKey) != 0 ? "⇧" : "") + (modifiers & UInt32(cmdKey) != 0 ? "⌘" : "") + key
    }
    static let recordingClear = Self(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | cmdKey), key: "K")
    static let defaults: [String: Self] = [
        "capture": .init(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | shiftKey), key: "1"),
        "translation": .init(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey), key: "2"),
        ShortcutAction.clearRecordingAnnotations.rawValue: recordingClear
    ]
    static func validate(_ bindings: [String: Self]) throws {
        var used = Set<String>()
        for action in ShortcutAction.allCases {
            guard let b = bindings[action.rawValue] else { continue }
            let id = "\(b.keyCode):\(b.modifiers)"
            guard used.insert(id).inserted else { throw CoreError.message("同一个组合键不能用于两个动作。") }
        }
    }
}

@MainActor final class GlobalShortcuts {
    @MainActor final class MenuTracking {
        let menu: NSMenu
        var cancelPendingCapture: (() -> Void)?
        init(_ menu: NSMenu) { self.menu = menu }
    }
    var onAction: ((ShortcutAction) -> Void)?
    var onFailure: ((String) -> Void)?
    var registeredCount: Int { references.count }
    private var references: [String: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var menuObserver: CFRunLoopObserver?
    private(set) var trackingMenu: MenuTracking?
    nonisolated private static let signature: OSType = 0x494E4B54
    private(set) var bindings: [String: ShortcutBinding] = [:]
    private var suspended = false
    private var recordingActive = false
    var recordingClearBinding: ShortcutBinding? {
        let key = ShortcutAction.clearRecordingAnnotations.rawValue
        return references[key] == nil ? nil : bindings[key]
    }
    func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context, let action = GlobalShortcuts.action(for: event) else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in owner.onAction?(action) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuTrackingChanged), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuTrackingChanged), name: NSMenu.didEndTrackingNotification, object: nil)
    }
    nonisolated private static func action(for event: EventRef) -> ShortcutAction? {
        var id = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == signature else { return nil }
        return ShortcutAction.allCases.first { $0.number == id.id }
    }
    @objc private func menuTrackingChanged(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        if notification.name == NSMenu.didEndTrackingNotification {
            if trackingMenu?.menu === menu { stopMenuTracking() }
            return
        }
        guard trackingMenu?.menu !== menu else { return }
        stopMenuTracking()
        trackingMenu = MenuTracking(menu)
        // AppKit leaves Carbon hot keys queued during menu tracking. Consume only
        // our registered capture press so it won't fire again when the menu closes.
        let activity: CFRunLoopActivity = [.beforeSources, .beforeWaiting]
        menuObserver = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.handleMenuCapture() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), menuObserver, CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
    }
    private func handleMenuCapture() {
        guard let trackingMenu, references[ShortcutAction.capture.rawValue] != nil else { return }
        let queue = GetMainEventQueue()
        // Esc starts a fade before didEndTracking. Leave the key for AppKit,
        // but cancel the pending snapshot before it can reopen a capture panel.
        if let cancel = trackingMenu.cancelPendingCapture, FindSpecificEventInQueue(queue, { event, _ in
            guard let event, GetEventClass(event) == kEventClassKeyboard, GetEventKind(event) == kEventRawKeyDown else { return false }
            var key: UInt32 = 0
            return DarwinBoolean(GetEventParameter(event, EventParamName(kEventParamKeyCode), EventParamType(typeUInt32),
                                                   nil, MemoryLayout<UInt32>.size, nil, &key) == noErr && key == kVK_Escape)
        }, nil) != nil { cancel() }
        guard let press = FindSpecificEventInQueue(queue, { event, _ in
            guard let event, GetEventClass(event) == kEventClassKeyboard, GetEventKind(event) == kEventHotKeyPressed else { return false }
            return DarwinBoolean(GlobalShortcuts.action(for: event) == .capture)
        }, nil), RemoveEventFromQueue(queue, press) == noErr else { return }
        onAction?(.capture)
    }
    private func stopMenuTracking() {
        trackingMenu?.cancelPendingCapture?()
        if let menuObserver { CFRunLoopObserverInvalidate(menuObserver) }
        menuObserver = nil
        trackingMenu = nil
    }
    func apply(_ proposed: [String: ShortcutBinding], checking action: ShortcutAction? = nil) throws {
        try ShortcutBinding.validate(proposed)
        guard handler != nil else { throw CoreError.message("无法安装全局快捷键监听，请重新打开应用。") }
        let previous = bindings
        clear(); bindings = proposed
        do {
            try registerAll()
            if action == .clearRecordingAnnotations && !recordingActive {
                // Test a user-selected combination without reserving it outside recording.
                try register(.clearRecordingAnnotations)
                unregisterRecordingClear()
            }
            suspended = false
        }
        catch {
            clear(); bindings = previous
            let failures = registerBestEffort()
            if !failures.isEmpty { onFailure?("原快捷键恢复失败：\(failures.joined(separator: "；"))") }
            throw error
        }
    }
    /// Registers each configured shortcut independently so one occupied key
    /// does not disable unrelated shortcuts at launch or after resuming.
    @discardableResult func applyBestEffort(_ proposed: [String: ShortcutBinding]) -> [String] {
        do { try ShortcutBinding.validate(proposed) }
        catch { return [error.localizedDescription] }
        guard handler != nil else { return ["无法安装全局快捷键监听，请重新打开应用。"] }
        clear(); bindings = proposed; suspended = false
        return registerBestEffort()
    }
    func setRecordingActive(_ active: Bool) {
        guard active != recordingActive else { return }
        recordingActive = active
        guard active else { unregisterRecordingClear(); return }
        guard !suspended, handler != nil else { return }
        do { try register(.clearRecordingAnnotations) }
        catch { onFailure?(error.localizedDescription) }
    }
    private func unregisterRecordingClear() {
        if let reference = references.removeValue(forKey: ShortcutAction.clearRecordingAnnotations.rawValue) {
            UnregisterEventHotKey(reference)
        }
    }
    private func registerAll() throws {
        for action in ShortcutAction.allCases where action != .clearRecordingAnnotations || recordingActive {
            try register(action)
        }
    }
    private func registerBestEffort() -> [String] {
        var failures: [String] = []
        for action in ShortcutAction.allCases where action != .clearRecordingAnnotations || recordingActive {
            do { try register(action) }
            catch { failures.append("\(action.title)：\(error.localizedDescription)") }
        }
        return failures
    }
    private func register(_ action: ShortcutAction) throws {
        guard let b = bindings[action.rawValue] else { return }
        var reference: EventHotKeyRef?
        let result = RegisterEventHotKey(b.keyCode, b.modifiers, EventHotKeyID(signature: Self.signature, id: action.number), GetApplicationEventTarget(), 0, &reference)
        guard result == noErr, let reference else { throw CoreError.message("\(b.display) 已被其他应用占用，请换一个组合键。") }
        references[action.rawValue] = reference
    }
    func suspend(_ flag: Bool) {
        if flag && !suspended { clear(); suspended = true }
        else if !flag && suspended {
            suspended = false
            let failures = registerBestEffort()
            if !failures.isEmpty { onFailure?(failures.joined(separator: "；")) }
        }
    }
    func stop() {
        NotificationCenter.default.removeObserver(self)
        stopMenuTracking()
        clear(); if let handler { RemoveEventHandler(handler) }; handler = nil
    }
    private func clear() { references.values.forEach { UnregisterEventHotKey($0) }; references.removeAll() }
}

struct ShortcutRecorder: NSViewRepresentable {
    let binding: ShortcutBinding?
    let onRecord: (ShortcutBinding) -> Void
    let onRecording: (Bool) -> Void
    @Environment(\.isEnabled) private var enabled
    func makeNSView(context: Context) -> ShortcutRecorderControl { let v = ShortcutRecorderControl(); v.onRecord = onRecord; v.onRecording = onRecording; return v }
    func updateNSView(_ v: ShortcutRecorderControl, context: Context) {
        v.hasBinding = binding != nil
        v.value = binding?.display ?? "点击录制"
        v.enabled = enabled
        v.needsDisplay = true
        v.window?.invalidateCursorRects(for: v)
    }
    static func dismantleNSView(_ view: ShortcutRecorderControl, coordinator: ()) { view.finish() }
}
@MainActor final class ShortcutRecorderControl: NSView {
    var enabled = true { didSet { if !enabled { finish() }; setAccessibilityEnabled(enabled) } }
    var hasBinding = false
    var value = "点击录制"
    var onRecord: ((ShortcutBinding) -> Void)?
    var onRecording: ((Bool) -> Void)?
    private var recording = false
    private var hovering = false
    private var warning = ""
    private var tracking: NSTrackingArea?
    override var acceptsFirstResponder: Bool { enabled }
    override func resetCursorRects() { super.resetCursorRects(); if enabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override init(frame frameRect: NSRect) { super.init(frame:frameRect); setAccessibilityElement(true); setAccessibilityRole(.button) }
    required init?(coder: NSCoder) { nil }
    override func mouseDown(with event: NSEvent) { guard enabled else { return }; window?.makeFirstResponder(self); recording = true; warning = ""; onRecording?(true); needsDisplay = true }
    override func resignFirstResponder() -> Bool { finish(); return true }
    func finish() { if recording { recording = false; onRecording?(false); needsDisplay = true } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { if recording { keyDown(with: event); return true }; return false }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { finish(); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let functionNames: [UInt16: String] = [122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",105:"F13",107:"F14",113:"F15",106:"F16",64:"F17",79:"F18",80:"F19",90:"F20"]
        guard !flags.intersection([.command,.control,.option]).isEmpty || functionNames[event.keyCode] != nil else { warning = "请加上 ⌘ / ⌃ / ⌥"; needsDisplay = true; return }
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }; if flags.contains(.control) { carbon |= UInt32(controlKey) }; if flags.contains(.option) { carbon |= UInt32(optionKey) }; if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        let special: [UInt16: String] = [36:"↩",48:"⇥",49:"Space",51:"⌫",123:"←",124:"→",125:"↓",126:"↑"]
        let key = functionNames[event.keyCode] ?? special[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard !key.isEmpty else { return }
        finish(); onRecord?(.init(keyCode: UInt32(event.keyCode), modifiers: carbon, key: key)); window?.makeFirstResponder(nil)
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: AppStyle.Radius.control, yRadius: AppStyle.Radius.control)
        let fill: NSColor = recording
            ? NSColor.controlAccentColor.withAlphaComponent(0.10)
            : NSColor.labelColor.withAlphaComponent(hovering ? 0.08 : 0.045)
        let stroke: NSColor = recording
            ? NSColor.controlAccentColor
            : NSColor.labelColor.withAlphaComponent(hovering ? 0.18 : 0.12)
        fill.setFill(); path.fill()
        stroke.setStroke(); path.lineWidth = recording ? 1.5 : 1; path.stroke()
        let text = recording ? (warning.isEmpty ? "按下组合键 · Esc 取消" : warning) : value
        let font: NSFont = recording || hasBinding
            ? .systemFont(ofSize: AppStyle.Fonts.bodyPointSize, weight: .medium)
            : .systemFont(ofSize: AppStyle.Fonts.compactPointSize, weight: .regular)
        let color: NSColor = recording
            ? .controlAccentColor
            : (hasBinding ? .labelColor : .tertiaryLabelColor)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
        setAccessibilityRole(.button); setAccessibilityLabel("快捷键：\(value)"); setAccessibilityHelp("点击后按下组合键，Escape 取消")
    }
    override func accessibilityPerformPress() -> Bool { guard enabled else { return false }; window?.makeFirstResponder(self); recording = true; onRecording?(true); needsDisplay = true; return true }
}
