import AppKit

/// Brief feedback for actions that leave the workspace in the background.
@MainActor final class TransientFeedback {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String?) {
        dismissTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
        guard let message,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: AppStyle.Fonts.bodyPointSize, weight: .medium)
        let size = CGSize(width: ceil(label.intrinsicContentSize.width) + 2 * AppStyle.Space.lg, height: AppStyle.Size.control)
        label.frame = CGRect(x: AppStyle.Space.lg, y: (size.height - label.intrinsicContentSize.height) / 2,
                             width: size.width - 2 * AppStyle.Space.lg, height: label.intrinsicContentSize.height)
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = AppStyle.Radius.panel
        background.layer?.masksToBounds = true
        background.addSubview(label)

        let frame = CGRect(x: screen.visibleFrame.midX - size.width / 2,
                           y: screen.visibleFrame.maxY - size.height - AppStyle.Space.lg, width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = background
        self.panel = panel
        panel.orderFrontRegardless()
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            self?.show(nil)
        }
    }
}
