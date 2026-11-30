import AppKit
import SwiftUI

/// Native layout and text input checks using generated text only.
@MainActor enum TranslationViewChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let scroll = TranslationScrollView(frame: CGRect(x: 0, y: 0, width: 340, height: 180))
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        let input = scroll.input
        input.placeholder = "输入或粘贴文字"
        scroll.layoutSubtreeIfNeeded()
        try require(input.frame.width > 300, "Input did not track the viewport width")
        try require(scroll.scrollerStyle == .overlay && scroll.autohidesScrollers && !scroll.hasHorizontalScroller,
                    "Text area did not use auto-hiding overlay scrollers")
        let placeholderOrigin = input.textContainerOrigin
        input.string = input.placeholder
        input.sizeToFit()
        guard let manager = input.layoutManager, let container = input.textContainer else { throw failure("Missing native text layout") }
        manager.ensureLayout(for: container)
        let firstLine = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        try require(firstLine.minX + input.textContainerOrigin.x == placeholderOrigin.x &&
                    firstLine.minY + input.textContainerOrigin.y == placeholderOrigin.y,
                    "Placeholder and input used different first-line origins")
        try require(input.frame.height <= scroll.contentSize.height + 1, "Short input unnecessarily overflowed its viewport")
        let shortWidth = input.frame.width
        input.string = (1...80).map { "第\($0)行 Screenshot 4827 · 中英混排文本" }.joined(separator: "\n")
        input.sizeToFit()
        scroll.layoutSubtreeIfNeeded()
        try require(input.frame.height > scroll.contentSize.height * 3, "Long input could not scroll")
        try require(abs(input.frame.width - shortWidth) < 1, "Scrollbar changed the text width")
        input.string = "短文本"; input.sizeToFit(); scroll.layoutSubtreeIfNeeded()
        try require(input.frame.height <= scroll.contentSize.height + 1, "Removing long text left a scrollable empty area")

        input.string = ""
        input.setSelectedRange(NSRange(location: 0, length: 0))
        input.setMarkedText("中文候选", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(input.hasMarkedText(), "Native input lost marked-text composition")
        input.insertText("中文输入", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(input.string == "中文输入" && !input.hasMarkedText(), "Native input did not commit composition")
        input.undoManager?.removeAllActions()
        input.insertText("保持原文", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        input.undoManager?.undo()
        try require(input.string == "中文输入", "Native input undo did not restore the original text")
        let output = TranslationScrollView()
        try require(input.undoManager !== output.input.undoManager, "Input and output shared their undo history")
        input.insertText("独立撤销", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        output.input.undoManager?.removeAllActions()
        let undoMenu = NSMenuItem(title: "撤销", action: #selector(TranslationInputView.undo(_:)), keyEquivalent: "z")
        try require(input.validateMenuItem(undoMenu), "The input's Undo menu remained disabled")
        input.doCommand(by: #selector(TranslationInputView.undo(_:)))
        try require(input.string == "中文输入", "Updating the output cleared the input's undo history")
        input.doCommand(by: #selector(TranslationInputView.redo(_:)))
        try require(input.string == "独立撤销", "Native Redo command did not reach the input's undo history")

        let model = AppModel(storeDirectory: directory.appendingPathComponent("translation-layout-database"))
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            model.sourceText = ""; model.translatedText = ""
            try snapshot(TranslationView(model: model), size: CGSize(width: 740, height: 465), appearance: appearance,
                         to: directory.appendingPathComponent("translation-empty-\(name).png"))
            model.sourceText = "截图后保留应用窗口。\nCapture text, then translate.\n订单金额：¥128.50，编号 INK-4827。"
            model.translatedText = "Keep the app window visible after capturing.\n识别文字，然后翻译。\nOrder amount: ¥128.50, reference INK-4827."
            try snapshot(TranslationView(model: model), size: CGSize(width: 740, height: 540), appearance: appearance,
                         to: directory.appendingPathComponent("translation-result-\(name).png"))
        }
        return ["placeholderAndCaretOrigin": "passed", "shortTextFitsViewport": "passed", "longTextScrollsWithoutReflow": "passed",
                "deletingTextRemovesOverflow": "passed", "nativeIMEAndUndo": "passed: programmatic text-input commands", "inputAndOutputUndoAreIndependent": "passed",
                "scrollbars": "native small overlay, auto-hide enabled", "appearanceSnapshots": "light and dark"]
    }
    private static func snapshot<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size); host.appearance = NSAppearance(named: appearance)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Cannot render translation layout") }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode translation layout") }
        try data.write(to: url)
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.translation-view", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
