import AppKit

/// Keeps the current app bundle available while the user works in System Settings.
@MainActor final class ScreenCapturePermissionGuide {
    private let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
    private var panel: NSPanel?
    private var placementTask: Task<Void, Never>?
    var onRestart: (() -> Void)?

    func show() {
        guard bundleURL.isFileURL, bundleURL.pathExtension.lowercased() == "app" else { return }
        let panel = self.panel.flatMap { $0.isVisible ? $0 : nil } ?? makePanel()
        self.panel = panel
        placementTask?.cancel()
        // Launching System Settings can finish before it orders its window onscreen.
        placementTask = Task { [weak self, weak panel] in
            for _ in 0..<8 {
                guard !Task.isCancelled, let self, let panel else { return }
                if let settingsFrame = Self.settingsWindowFrame() {
                    self.present(panel, below: settingsFrame)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            }
            guard !Task.isCancelled, let panel else { return }
            self?.present(panel, below: nil)
        }
    }

    private func present(_ panel: NSPanel, below settingsFrame: CGRect?) {
        if let settingsFrame,
           let screen = NSScreen.screens.max(by: { Self.overlap($0.frame, settingsFrame) < Self.overlap($1.frame, settingsFrame) }),
           Self.overlap(screen.frame, settingsFrame) > 0 {
            panel.setFrameOrigin(ScreenCapturePermissionGuidePlacement.origin(for: panel.frame.size, below: settingsFrame, within: screen.visibleFrame))
        } else if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let visibleFrame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visibleFrame.maxX - panel.frame.width - 20,
                                         y: visibleFrame.minY + 20))
        }
        panel.orderFrontRegardless()
    }

    func close() {
        placementTask?.cancel()
        panel?.orderOut(nil)
    }

    private static func settingsWindowFrame() -> CGRect? {
        let settingsPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").map(\.processIdentifier))
        guard !settingsPIDs.isEmpty, let primaryTop = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, settingsPIDs.contains(pid),
                  window[kCGWindowLayer as String] as? Int == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 300, frame.height >= 300 else { continue }
            // WindowServer uses a top-left origin, including on secondary displays.
            return CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
        }
        return nil
    }

    private static func overlap(_ first: CGRect, _ second: CGRect) -> CGFloat {
        let intersection = first.intersection(second)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private func makePanel() -> NSPanel {
        let contentWidth: CGFloat = 376
        let conflictingCopy = ScreenCapturePermission.conflictingCopy()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: contentWidth + 2 * AppStyle.Space.lg, height: 230),
                            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "录屏权限助手"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let lead = conflictingCopy == nil ? "将下方的应用拖到「录屏与系统录音」列表并开启权限。" : "检测到另一份同名 InkTray，签名与当前版本不同。"
        let instructions = NSTextField(wrappingLabelWithString: lead)
        instructions.font = .systemFont(ofSize: AppStyle.Fonts.bodyPointSize)
        instructions.preferredMaxLayoutWidth = contentWidth
        instructions.toolTip = conflictingCopy?.path

        let repairText = AppVersion.isDevelopment
            ? "开启「InkTray Development」的权限后，点击下方按钮重启开发版。"
            : "如果列表里的 InkTray 已开启且截图仍失败，请移除那条旧记录，再拖入下方应用、开启权限并重启。"
        let repair = NSTextField(wrappingLabelWithString: repairText)
        repair.font = .systemFont(ofSize: AppStyle.Fonts.captionPointSize)
        repair.textColor = .secondaryLabelColor
        repair.preferredMaxLayoutWidth = contentWidth

        let dragTile = PermissionAppDragTile(bundleURL: bundleURL)
        dragTile.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let folder = bundleURL.deletingLastPathComponent().path
        let pathLabel = NSTextField(labelWithString: "位置 · \((folder as NSString).abbreviatingWithTildeInPath)")
        pathLabel.font = .systemFont(ofSize: AppStyle.Fonts.captionPointSize)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = bundleURL.path
        pathLabel.setAccessibilityLabel("当前版本位置 \(bundleURL.path)")
        let reveal = NSButton(title: "在访达中显示", target: self, action: #selector(revealApplication))
        reveal.controlSize = .regular
        reveal.bezelStyle = .rounded
        let restart = NSButton(title: "重启当前版本", target: self, action: #selector(restartApplication))
        restart.controlSize = .regular
        restart.bezelStyle = .rounded
        let footer = NSStackView(views: [NSView(), reveal, restart])
        footer.alignment = .centerY
        footer.spacing = AppStyle.Space.sm

        let content = NSStackView(views: [instructions, repair, dragTile, pathLabel, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = AppStyle.Space.md
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let container = panel.contentView else { return panel }
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: AppStyle.Space.lg),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: AppStyle.Space.lg),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -AppStyle.Space.lg),
            instructions.widthAnchor.constraint(equalTo: content.widthAnchor),
            repair.widthAnchor.constraint(equalTo: content.widthAnchor),
            dragTile.widthAnchor.constraint(equalTo: content.widthAnchor),
            pathLabel.widthAnchor.constraint(equalTo: content.widthAnchor),
            footer.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        panel.setContentSize(NSSize(width: contentWidth + 2 * AppStyle.Space.lg, height: ceil(content.fittingSize.height) + 2 * AppStyle.Space.lg))
        return panel
    }

    @objc private func revealApplication() {
        NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
    }

    @objc private func restartApplication() {
        onRestart?()
    }
}

@MainActor private final class PermissionAppDragTile: NSBox, NSDraggingSource {
    private let bundleURL: URL
    private let icon: NSImage
    private var isDragging = false

    init(bundleURL: URL) {
        self.bundleURL = bundleURL
        self.icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 1
        borderColor = .separatorColor
        fillColor = .controlBackgroundColor
        cornerRadius = AppStyle.Radius.control
        contentViewMargins = NSSize(width: 10, height: 0)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("拖拽 InkTray 应用")
        setAccessibilityHelp("将应用拖到系统设置的录屏与系统录音列表。")

        let image = NSImageView(image: icon)
        image.imageScaling = .scaleProportionallyUpOrDown
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 28),
            image.heightAnchor.constraint(equalToConstant: 28)
        ])
        let name = NSTextField(labelWithString: AppVersion.displayName)
        name.font = .systemFont(ofSize: AppStyle.Fonts.bodyPointSize, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        let hint = NSTextField(labelWithString: "拖到列表")
        hint.textColor = .secondaryLabelColor
        hint.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [image, name, NSView(), hint])
        row.alignment = .centerY
        row.spacing = AppStyle.Space.sm
        contentView = row
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDragging else { return }
        isDragging = true
        let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let location = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: location.x - 18, y: location.y - 18, width: 36, height: 36), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
    }
}
