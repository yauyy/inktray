import AppKit

@MainActor final class PinCloseConfirmation: NSObject {
    enum Kind {
        case image, recording, unsavedRecording

        var title: String {
            switch self {
            case .image: "关闭图片贴图？"
            case .recording, .unsavedRecording: "关闭录制窗口？"
            }
        }

        var detail: String? {
            switch self {
            case .image: "如需保留图片，可以先用贴图的右键菜单另存。"
            case .recording: nil
            case .unsavedRecording: "这段录制尚未保存。"
            }
        }
    }

    enum Action {
        case cancel, close, save

        fileprivate init(_ response: NSApplication.ModalResponse) {
            switch response {
            case .OK: self = .close
            case .continue: self = .save
            default: self = .cancel
            }
        }
    }

    private let panel: NSPanel
    private let suppression: NSButton

    static func present(for owner: NSWindow, kind: Kind, completion: @escaping (Action, Bool) -> Void) {
        guard owner.attachedSheet == nil else { return }
        let dialog = PinCloseConfirmation(kind: kind, appearance: owner.appearance)
        owner.beginSheet(dialog.panel) { response in
            let result = Action(response)
            let suppress = dialog.suppression.state == .on
            // AppKit detaches the sheet after invoking the completion handler.
            DispatchQueue.main.async { completion(result, suppress) }
        }
    }

    private init(kind: Kind, appearance: NSAppearance?) {
        panel = ConfirmationPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        suppression = NSButton(checkboxWithTitle: kind == .unsavedRecording ? "以后直接丢弃未保存的录制" : "以后不再提示",
                               target: nil, action: nil)
        super.init()
        panel.title = kind.title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.appearance = appearance

        let title = NSTextField(labelWithString: kind.title)
        title.font = .systemFont(ofSize: AppStyle.Fonts.headingPointSize, weight: .semibold)
        var labels = [title]
        if let detail = kind.detail {
            let label = NSTextField(wrappingLabelWithString: detail)
            label.preferredMaxLayoutWidth = 288
            label.font = .systemFont(ofSize: AppStyle.Fonts.bodyPointSize)
            label.textColor = .secondaryLabelColor
            labels.append(label)
        }
        let header = NSStackView(views: labels)
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = AppStyle.Space.xs
        suppression.controlSize = .regular

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelClose))
        cancel.controlSize = .regular
        cancel.keyEquivalent = "\u{1b}"
        let primary = NSButton(title: kind == .unsavedRecording ? "保存并关闭" : "关闭",
                               target: self, action: kind == .unsavedRecording ? #selector(saveAndClose) : #selector(confirmClose))
        primary.controlSize = .regular
        primary.keyEquivalent = "\r"

        var actions: [NSView] = [NSView(), cancel]
        if kind == .unsavedRecording {
            let discard = NSButton(title: "丢弃录制", target: self, action: #selector(confirmClose))
            discard.controlSize = .regular
            discard.hasDestructiveAction = true
            actions.append(discard)
        }
        actions.append(primary)
        panel.defaultButtonCell = primary.cell as? NSButtonCell
        let footer = NSStackView(views: actions)
        footer.spacing = AppStyle.Space.sm

        let separator = NSBox()
        separator.boxType = .separator
        let content = NSView()
        let stack = NSStackView(views: [header, suppression, separator, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = AppStyle.Space.md
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        panel.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: AppStyle.Space.lg),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -AppStyle.Space.lg),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: AppStyle.Space.lg),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -AppStyle.Space.lg),
            stack.widthAnchor.constraint(equalToConstant: 288),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        panel.setContentSize(content.fittingSize)
    }

    @objc private func cancelClose() { finish(.cancel) }
    @objc private func confirmClose() { finish(.OK) }
    @objc private func saveAndClose() { finish(.continue) }

    private func finish(_ response: NSApplication.ModalResponse) {
        panel.sheetParent?.endSheet(panel, returnCode: response)
    }

    private final class ConfirmationPanel: NSPanel {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.type == .keyDown, event.keyCode == 53, event.isARepeat { return true }
            return super.performKeyEquivalent(with: event)
        }
    }
}
