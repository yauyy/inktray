import AppKit
import SwiftUI

/// One native text layout for the placeholder, caret and entered text. Overlay
/// scrollers preserve the text width and disappear when the content fits.
struct TranslationTextArea: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var editable = true
    var accessibilityLabel = "原文输入"
    var onFocusChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> TranslationScrollView {
        let scroll = TranslationScrollView()
        scroll.input.delegate = context.coordinator
        updateNSView(scroll, context: context)
        return scroll
    }
    func updateNSView(_ scroll: TranslationScrollView, context: Context) {
        context.coordinator.parent = self
        let input = scroll.input
        input.isEditable = editable
        input.allowsUndo = editable
        input.placeholder = placeholder
        input.focusDidChange = onFocusChange
        input.focusRingType = onFocusChange == nil ? .default : .none
        input.setAccessibilityLabel(accessibilityLabel)
        // Do not replace text storage during Chinese/Japanese composition.
        if input.string != text && !input.hasMarkedText() {
            input.string = text
            input.sizeToFit()
            input.setSelectedRange(NSRange(location: 0, length: 0))
            input.scrollToBeginningOfDocument(nil)
            if editable { input.undoManager?.removeAllActions() }
        }
        input.needsDisplay = true
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TranslationTextArea
        init(_ parent: TranslationTextArea) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let input = notification.object as? NSTextView else { return }
            parent.text = input.string
            input.needsDisplay = true
        }
    }
}

@MainActor final class TranslationScrollView: NSScrollView {
    let input = TranslationInputView(frame: .zero)
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        borderType = .noBorder
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScroller?.controlSize = .small
        verticalScrollElasticity = .automatic
        automaticallyAdjustsContentInsets = false
        input.minSize = .zero
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.heightTracksTextView = false
        input.textContainer?.lineFragmentPadding = 0
        input.textContainerInset = NSSize(width: AppStyle.Space.lg, height: AppStyle.Space.sm)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = AppStyle.Fonts.readingLineSpacing
        input.defaultParagraphStyle = paragraphStyle
        input.font = .systemFont(ofSize: AppStyle.Fonts.readingPointSize)
        input.textColor = .labelColor
        input.typingAttributes = [
            .font: NSFont.systemFont(ofSize: AppStyle.Fonts.readingPointSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
        input.insertionPointColor = .controlAccentColor
        input.backgroundColor = .clear
        input.drawsBackground = false
        input.isRichText = false
        input.importsGraphics = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.allowsUndo = true
        input.isSelectable = true
        documentView = input
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        let size = contentSize
        if input.frame.width != size.width || input.minSize.height != size.height {
            input.minSize = NSSize(width: 0, height: size.height)
            input.setFrameSize(NSSize(width: size.width, height: max(size.height, input.frame.height)))
            input.sizeToFit()
        }
    }
}

@MainActor final class TranslationInputView: NSTextView {
    private let editingUndoManager = UndoManager()
    var focusDidChange: ((Bool) -> Void)?
    override var undoManager: UndoManager? { editingUndoManager }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let notifications = NotificationCenter.default
        let focusEvents: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        for event in focusEvents {
            notifications.removeObserver(self, name: event, object: nil)
            if let window {
                notifications.addObserver(self, selector: #selector(windowFocusDidChange(_:)), name: event, object: window)
            }
        }
        reportFocus()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { reportFocus() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { reportFocus() }
        return accepted
    }

    @objc private func windowFocusDidChange(_ notification: Notification) { reportFocus() }

    private func reportFocus() {
        guard focusDidChange != nil else { return }
        // AppKit updates firstResponder after calling its focus overrides.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.focusDidChange?(self.window?.isKeyWindow == true && self.window?.firstResponder === self)
        }
    }

    @objc func undo(_ sender: Any?) { if isEditable && allowsUndo { editingUndoManager.undo() } }
    @objc func redo(_ sender: Any?) { if isEditable && allowsUndo { editingUndoManager.redo() } }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) { return isEditable && allowsUndo && editingUndoManager.canUndo }
        if menuItem.action == #selector(redo(_:)) { return isEditable && allowsUndo && editingUndoManager.canRedo }
        return super.validateMenuItem(menuItem)
    }
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        // Drawing with the same text system also shares its font metrics and
        // first-line origin; a SwiftUI overlay has a different baseline.
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = AppStyle.Fonts.readingLineSpacing
        let storage = NSTextStorage(string: placeholder, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: AppStyle.Fonts.readingPointSize),
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: paragraphStyle
        ])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: textContainer?.containerSize ?? bounds.size)
        container.lineFragmentPadding = textContainer?.lineFragmentPadding ?? 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.drawGlyphs(forGlyphRange: layout.glyphRange(for: container), at: textContainerOrigin)
    }
}
