import AppKit

/// This is a sibling of the capture controls, never part of the image export.
/// It must not intercept clicks or drags even on a very small selection.
@MainActor final class CaptureTranslationHint: NSVisualEffectView {
    let index: Int

    init(index: Int, text: String, near paragraph: CGRect, pointer: CGPoint, in host: NSView) {
        self.index = index
        let bounds = host.bounds.insetBy(dx: 8, dy: 8)
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = min(380, max(1, bounds.width - 24))
        if label.fittingSize.height > bounds.height * 0.5 {
            label.preferredMaxLayoutWidth = min(bounds.width - 24, max(380, bounds.width * 0.65))
        }
        label.setAccessibilityLabel("原文")
        let size = label.fittingSize
        let width = min(bounds.width, ceil(size.width) + 24)
        let height = min(bounds.height, ceil(size.height) + 16)
        func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(max(bounds.minX, x), bounds.maxX - width),
                   y: min(max(bounds.minY, y), bounds.maxY - height), width: width, height: height)
        }
        let candidates = [frame(paragraph.minX, paragraph.maxY + 8),
                          frame(paragraph.minX, paragraph.minY - height - 8),
                          frame(paragraph.maxX + 8, paragraph.midY - height / 2),
                          frame(paragraph.minX - width - 8, paragraph.midY - height / 2),
                          frame(pointer.x + 16, pointer.y + 16),
                          frame(pointer.x - width - 16, pointer.y - height - 16)]
        let clear = candidates.filter { candidate in
            !candidate.contains(pointer) && !host.subviews.contains { !$0.isHidden && $0.frame.intersects(candidate) }
        }
        let chosen = clear.first { !$0.intersects(paragraph) } ?? clear.first ??
            candidates.first { !$0.contains(pointer) } ?? candidates[0]
        super.init(frame: chosen.integral)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
        layer?.borderWidth = 1 / (host.window?.backingScaleFactor ?? 1)
        layer?.borderColor = NSColor.separatorColor.cgColor
        label.frame = self.bounds.insetBy(dx: 12, dy: 8)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension SelectionView {
    func hideTranslationHint() {
        translationHint?.removeFromSuperview()
        translationHint = nil
    }

    @discardableResult func updateTranslationHover(at point: CGPoint) -> Bool {
        guard let hit = translationHit(at: point), let block = translationOverlay?.blocks[hit.index],
              !block.translatedText.isEmpty else {
            hideTranslationHint()
            return false
        }
        NSCursor.pointingHand.set()
        guard translationHint?.index != hit.index else { return true }
        hideTranslationHint()
        let hint = CaptureTranslationHint(index: hit.index, text: block.sourceText, near: hit.frame, pointer: point, in: self)
        addSubview(hint, positioned: .below, relativeTo: nil)
        translationHint = hint
        return true
    }

    func translationMenu(for event: NSEvent) -> NSMenu? {
        guard let hit = translationHit(at: convert(event.locationInWindow, from: nil)),
              let block = translationOverlay?.blocks[hit.index] else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func action(_ title: String, _ selector: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.tag = hit.index
            item.target = self
            item.isEnabled = enabled
        }
        action("复制此段译文", #selector(copyTranslatedParagraph(_:)), enabled: !block.translatedText.isEmpty)
        action("复制此段原文", #selector(copySourceParagraph(_:)))
        menu.addItem(.separator())
        action("重新翻译此段", #selector(retranslateParagraph(_:)), enabled: !presentation.isTranslating && onRetranslateParagraph != nil)
        return menu
    }

    @objc private func copyTranslatedParagraph(_ item: NSMenuItem) { copyParagraph(index: item.tag) }
    @objc private func copySourceParagraph(_ item: NSMenuItem) { copyParagraph(index: item.tag, source: true) }
    @objc private func retranslateParagraph(_ item: NSMenuItem) {
        guard presentation.isTranslationOverlayVisible, !presentation.isTranslating,
              translationOverlay?.blocks.indices.contains(item.tag) == true else { return }
        onRetranslateParagraph?(item.tag)
    }

    func copyParagraph(index: Int, source: Bool = false) {
        guard presentation.isTranslationOverlayVisible, let overlay = translationOverlay,
              overlay.blocks.indices.contains(index) else { return }
        let block = overlay.blocks[index]
        let text = source ? block.sourceText : block.translatedText
        if text.isEmpty {
            feedback = presentation.isTranslating ? "此段正在翻译" : "右键可重新翻译此段"
        } else if onCopyParagraph?(text) == true {
            feedback = source ? "已复制此段原文" : "已复制此段译文"
        } else {
            feedback = "写入剪贴板失败"
        }
        needsDisplay = true
    }
}
