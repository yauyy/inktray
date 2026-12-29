import AppKit

/// Interactive text selection over a settled screenshot region using local Vision OCR.
/// Selection highlights are rendered purely on screen and never baked into exported images.
@MainActor final class CaptureTextSelection {
    struct Position: Comparable, Equatable {
        let line: Int
        let offset: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.line != rhs.line ? lhs.line < rhs.line : lhs.offset < rhs.offset
        }
    }

    private struct LineData {
        let line: RecognizedTextLine
        let characters: [Character]
    }

    private enum Granularity { case character, word, line }

    private var lineData: [LineData] = []
    private var anchor: Position?
    private var focus: Position?
    private var initialRange: (Position, Position)?
    private var granularity: Granularity = .character
    private var dragOrigin: CGPoint?
    private var hasDragged = false
    private(set) var isDragging = false

    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var scannedArea: CGRect?
    private var scannedRevision: Int?

    var onLinesUpdated: (() -> Void)?

    var lines: [RecognizedTextLine] { lineData.map(\.line) }
    var hasRecognizedText: Bool { !lineData.isEmpty }
    var isScanning: Bool { task != nil }

    var selectionRange: (lower: Position, upper: Position)? {
        guard let anchor, let focus, anchor != focus else { return nil }
        return anchor < focus ? (anchor, focus) : (focus, anchor)
    }

    var hasSelection: Bool { selectionRange != nil }

    var selectedText: String {
        guard let (lower, upper) = selectionRange else { return "" }
        return text(from: lower, to: upper)
    }

    var allText: String {
        guard let last = lineData.indices.last else { return "" }
        return text(from: Position(line: 0, offset: 0), to: Position(line: last, offset: lineData[last].characters.count))
    }

    func reset() {
        generation = UUID()
        task?.cancel()
        task = nil
        scannedArea = nil
        scannedRevision = nil
        lineData = []
        clearSelection()
    }

    func clearSelection() {
        anchor = nil
        focus = nil
        initialRange = nil
        dragOrigin = nil
        hasDragged = false
        isDragging = false
        granularity = .character
    }

    /// Cancels any pending recognition when the selection or pixels are no longer eligible.
    func cancelPendingScan() {
        guard task != nil else { return }
        generation = UUID()
        task?.cancel()
        task = nil
        scannedArea = nil
        scannedRevision = nil
    }

    /// Schedules debounced local OCR for the current settled selection.
    func prepare(in view: SelectionView) {
        guard view.isImageReady, !view.isDraggingSelection, !view.presentation.isRefreshing,
              !view.privacyReview.isPending, view.document.tool == .select,
              !view.presentation.isColorPicking, !view.presentation.isTranslationOverlayVisible,
              let rect = view.selectedPixelRect, rect.width >= 8, rect.height >= 8 else {
            cancelPendingScan()
            return
        }
        if scannedArea == rect && scannedRevision == view.document.revision { return }
        reset()
        scannedArea = rect
        scannedRevision = view.document.revision
        let revision = view.document.revision
        let token = generation
        task = Task { [weak self, weak view] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, let view, !Task.isCancelled, self.generation == token,
                  view.isImageReady, !view.isDraggingSelection, !view.presentation.isRefreshing,
                  !view.privacyReview.isPending, view.document.tool == .select,
                  !view.presentation.isColorPicking, !view.presentation.isTranslationOverlayVisible,
                  view.selectedPixelRect == rect, view.document.revision == revision,
                  let image = view.document.flattened(in: rect) else { return }
            let worker = Task.detached(priority: .userInitiated) {
                try SystemOCR.recognizeSelectableLines(image, languageHint: "auto")
            }
            let recognized = try? await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: { worker.cancel() }
            )
            guard !Task.isCancelled, self.generation == token,
                  view.selectedPixelRect == rect, view.document.revision == revision,
                  !view.isDraggingSelection, !view.privacyReview.isPending else { return }
            self.task = nil
            self.applyLines(recognized ?? [])
            self.onLinesUpdated?()
        }
    }

    /// Applies pre-recognized lines for the given pixel rect and document revision.
    func setLines(_ lines: [RecognizedTextLine], forArea area: CGRect, revision: Int) {
        reset()
        scannedArea = area
        scannedRevision = revision
        applyLines(lines)
        onLinesUpdated?()
    }

    private func applyLines(_ lines: [RecognizedTextLine]) {
        lineData = lines.compactMap { line in
            let characters = Array(line.text)
            guard !characters.isEmpty, characters.count == line.characterRects.count else { return nil }
            return LineData(line: line, characters: characters)
        }
        clearSelection()
    }

    @discardableResult func selectAll() -> Bool {
        guard let last = lineData.indices.last else { return false }
        anchor = Position(line: 0, offset: 0)
        focus = Position(line: last, offset: lineData[last].characters.count)
        initialRange = nil
        isDragging = false
        granularity = .character
        return true
    }

    func lineText(at index: Int) -> String? {
        guard lineData.indices.contains(index) else { return nil }
        return lineData[index].line.text
    }

    func hitRects(in imageRect: CGRect) -> [CGRect] {
        guard !imageRect.isEmpty else { return [] }
        return lineData.compactMap { data in
            let rect = Self.hitRect(for: data.line.normalizedRect, in: imageRect)
            return rect.isEmpty ? nil : rect
        }
    }

    func hitLineIndex(at point: CGPoint, in imageRect: CGRect) -> Int? {
        guard !lineData.isEmpty, !imageRect.isEmpty else { return nil }
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, data) in lineData.enumerated() {
            let rect = Self.hitRect(for: data.line.normalizedRect, in: imageRect)
            guard rect.contains(point) else { continue }
            let dy = abs(point.y - rect.midY)
            if dy < bestDistance {
                bestDistance = dy
                bestIndex = index
            }
        }
        return bestIndex
    }

    func isOverText(at point: CGPoint, in imageRect: CGRect) -> Bool {
        hitLineIndex(at: point, in: imageRect) != nil
    }

    @discardableResult
    func begin(at point: CGPoint, clickCount: Int, shift: Bool, in imageRect: CGRect) -> Bool {
        guard !lineData.isEmpty, !imageRect.isEmpty else { return false }
        if shift, anchor != nil, let pos = caretPosition(forDragAt: point, in: imageRect) {
            granularity = .character
            initialRange = nil
            focus = pos
            dragOrigin = point
            hasDragged = true
            isDragging = true
            return true
        }
        guard let lineIndex = hitLineIndex(at: point, in: imageRect) else { return false }
        let nx = (point.x - imageRect.minX) / imageRect.width
        if clickCount >= 3 {
            let range = lineRange(for: lineIndex)
            anchor = range.0
            focus = range.1
            initialRange = range
            granularity = .line
            dragOrigin = point
            hasDragged = false
            isDragging = true
            return true
        }
        if clickCount == 2 {
            let charIndex = characterIndex(atNormalizedX: nx, in: lineIndex)
            let range = wordRange(atCharIndex: charIndex, in: lineIndex)
            anchor = range.0
            focus = range.1
            initialRange = range
            granularity = .word
            dragOrigin = point
            hasDragged = false
            isDragging = true
            return true
        }
        let pos = Position(line: lineIndex, offset: caretOffset(atNormalizedX: nx, in: lineIndex))
        anchor = pos
        focus = pos
        initialRange = nil
        granularity = .character
        dragOrigin = point
        hasDragged = false
        isDragging = true
        return true
    }

    func update(at point: CGPoint, in imageRect: CGRect) {
        guard isDragging, !lineData.isEmpty, !imageRect.isEmpty else { return }
        if !hasDragged, let dragOrigin {
            guard hypot(point.x - dragOrigin.x, point.y - dragOrigin.y) >= 3 else { return }
            hasDragged = true
        }
        switch granularity {
        case .character:
            if let pos = caretPosition(forDragAt: point, in: imageRect) { focus = pos }
        case .word:
            guard let initialRange, let lineIndex = targetLineIndex(forDragAt: point, in: imageRect) else { return }
            let nx = (point.x - imageRect.minX) / imageRect.width
            let current = wordRange(atCharIndex: characterIndex(atNormalizedX: nx, in: lineIndex), in: lineIndex)
            applyExpandedRange(current, initial: initialRange)
        case .line:
            guard let initialRange, let lineIndex = targetLineIndex(forDragAt: point, in: imageRect) else { return }
            applyExpandedRange(lineRange(for: lineIndex), initial: initialRange)
        }
    }

    func finish() {
        isDragging = false
        dragOrigin = nil
        hasDragged = false
        initialRange = nil
        granularity = .character
        if !hasSelection { anchor = nil; focus = nil }
    }

    func highlightRects(in imageRect: CGRect) -> [CGRect] {
        guard let (lower, upper) = selectionRange, !imageRect.isEmpty else { return [] }
        var rects: [CGRect] = []
        for l in lower.line...upper.line where lineData.indices.contains(l) {
            let data = lineData[l]
            let charRects = data.line.characterRects
            let start = l == lower.line ? min(max(0, lower.offset), charRects.count) : 0
            let end = l == upper.line ? min(max(0, upper.offset), charRects.count) : charRects.count
            guard start < end else { continue }
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            for i in start..<end {
                minX = min(minX, charRects[i].minX)
                maxX = max(maxX, charRects[i].maxX)
            }
            guard maxX > minX else { continue }
            let lineRect = data.line.normalizedRect
            let normalized = CGRect(x: minX, y: lineRect.minY, width: maxX - minX, height: lineRect.height)
            let rect = Self.viewRect(for: normalized, in: imageRect)
                .insetBy(dx: -1.5, dy: -1.5)
                .intersection(imageRect)
            if !rect.isNull, !rect.isEmpty { rects.append(rect) }
        }
        return rects
    }

    func draw(in imageRect: CGRect) {
        let rects = highlightRects(in: imageRect)
        guard !rects.isEmpty else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.32).setFill()
        for rect in rects {
            let radius = min(3, min(rect.width, rect.height) / 3)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }

    private func applyExpandedRange(_ current: (Position, Position), initial: (Position, Position)) {
        if current.1 <= initial.0 {
            anchor = initial.1
            focus = current.0
        } else if current.0 >= initial.1 {
            anchor = initial.0
            focus = current.1
        } else {
            anchor = initial.0
            focus = initial.1
        }
    }

    private func lineRange(for lineIndex: Int) -> (Position, Position) {
        (Position(line: lineIndex, offset: 0), Position(line: lineIndex, offset: lineData[lineIndex].characters.count))
    }

    private func wordRange(atCharIndex charIndex: Int, in lineIndex: Int) -> (Position, Position) {
        let data = lineData[lineIndex]
        let count = data.characters.count
        guard count > 0 else { return (Position(line: lineIndex, offset: 0), Position(line: lineIndex, offset: 0)) }
        let clamped = min(max(0, charIndex), count - 1)
        let text = data.line.text
        let stringIndex = text.index(text.startIndex, offsetBy: clamped)
        let utf16Offset = text.utf16.distance(from: text.utf16.startIndex,
                                              to: stringIndex.samePosition(in: text.utf16) ?? text.utf16.startIndex)
        let nsRange = NSAttributedString(string: text).doubleClick(at: utf16Offset)
        if let range = Range(nsRange, in: text) {
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            let end = text.distance(from: text.startIndex, to: range.upperBound)
            if start < end {
                return (Position(line: lineIndex, offset: start), Position(line: lineIndex, offset: end))
            }
        }
        return (Position(line: lineIndex, offset: clamped), Position(line: lineIndex, offset: clamped + 1))
    }

    private func caretPosition(forDragAt point: CGPoint, in imageRect: CGRect) -> Position? {
        guard let lineIndex = targetLineIndex(forDragAt: point, in: imageRect) else { return nil }
        let nx = (point.x - imageRect.minX) / imageRect.width
        return Position(line: lineIndex, offset: caretOffset(atNormalizedX: nx, in: lineIndex))
    }

    private func targetLineIndex(forDragAt point: CGPoint, in imageRect: CGRect) -> Int? {
        guard !lineData.isEmpty, imageRect.width > 0, imageRect.height > 0 else { return nil }
        let nx = (point.x - imageRect.minX) / imageRect.width
        let ny = (point.y - imageRect.minY) / imageRect.height

        var rowMatches: [Int] = []
        for (index, data) in lineData.enumerated() {
            let r = data.line.normalizedRect
            let pad = min(r.height * 0.25, 0.015)
            if ny >= r.minY - pad && ny <= r.maxY + pad {
                rowMatches.append(index)
            }
        }
        let candidates: [Int]
        if !rowMatches.isEmpty {
            candidates = rowMatches
        } else {
            let minVerticalDistance = lineData.map { verticalDistance(ny, to: $0.line.normalizedRect) }.min() ?? 0
            candidates = lineData.indices.filter {
                verticalDistance(ny, to: lineData[$0].line.normalizedRect) <= minVerticalDistance + 0.004
            }
        }
        return candidates.min { lhs, rhs in
            let lRect = lineData[lhs].line.normalizedRect
            let rRect = lineData[rhs].line.normalizedRect
            let lh = horizontalDistance(nx, to: lRect)
            let rh = horizontalDistance(nx, to: rRect)
            if abs(lh - rh) > 0.0005 { return lh < rh }
            return abs(ny - lRect.midY) < abs(ny - rRect.midY)
        }
    }

    private func caretOffset(atNormalizedX nx: CGFloat, in lineIndex: Int) -> Int {
        let rects = lineData[lineIndex].line.characterRects
        var runningMidX: CGFloat = -.greatestFiniteMagnitude
        for (index, rect) in rects.enumerated() {
            runningMidX = max(runningMidX, rect.midX)
            if nx < runningMidX { return index }
        }
        return rects.count
    }

    private func characterIndex(atNormalizedX nx: CGFloat, in lineIndex: Int) -> Int {
        let rects = lineData[lineIndex].line.characterRects
        guard !rects.isEmpty else { return 0 }
        if let containing = rects.indices.first(where: { nx >= rects[$0].minX && nx <= rects[$0].maxX }) {
            return containing
        }
        return rects.indices.min { abs(nx - rects[$0].midX) < abs(nx - rects[$1].midX) } ?? 0
    }

    private func text(from lower: Position, to upper: Position) -> String {
        guard lower < upper, lineData.indices.contains(lower.line), lineData.indices.contains(upper.line) else { return "" }
        var parts: [(lineIndex: Int, text: String)] = []
        for l in lower.line...upper.line {
            let chars = lineData[l].characters
            let start = l == lower.line ? min(max(0, lower.offset), chars.count) : 0
            let end = l == upper.line ? min(max(0, upper.offset), chars.count) : chars.count
            guard start < end else { continue }
            parts.append((l, String(chars[start..<end])))
        }
        guard !parts.isEmpty else { return "" }
        var output = parts[0].text
        for idx in 1..<parts.count {
            let prevRect = lineData[parts[idx - 1].lineIndex].line.normalizedRect
            let currRect = lineData[parts[idx].lineIndex].line.normalizedRect
            let sameRow = SystemOCR.isSameVisualRow(prevRect, currRect) &&
                currRect.minX >= prevRect.maxX - min(prevRect.height, currRect.height) * 0.5
            output += (sameRow ? " " : "\n") + parts[idx].text
        }
        return output
    }

    private func verticalDistance(_ y: CGFloat, to rect: CGRect) -> CGFloat {
        if y < rect.minY { return rect.minY - y }
        if y > rect.maxY { return y - rect.maxY }
        return 0
    }

    private func horizontalDistance(_ x: CGFloat, to rect: CGRect) -> CGFloat {
        if x < rect.minX { return rect.minX - x }
        if x > rect.maxX { return x - rect.maxX }
        return 0
    }

    private static func viewRect(for normalized: CGRect, in imageRect: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + normalized.minX * imageRect.width,
               y: imageRect.minY + normalized.minY * imageRect.height,
               width: normalized.width * imageRect.width,
               height: normalized.height * imageRect.height)
    }

    private static func hitRect(for normalized: CGRect, in imageRect: CGRect) -> CGRect {
        viewRect(for: normalized, in: imageRect).insetBy(dx: -2.5, dy: -1.5).intersection(imageRect)
    }
}

extension SelectionView {
    var textSelectionImageRect: CGRect? {
        selectedPixelRect?.applying(assetToView)
    }

    var hasTextSelection: Bool {
        isTextSelectionActive && textSelection.hasSelection
    }

    func prepareTextSelection() {
        textSelection.prepare(in: self)
    }

    func clearTextSelection() {
        guard textSelection.hasSelection || textSelection.isDragging else { return }
        textSelection.clearSelection()
        needsDisplay = true
    }

    func invalidateTextSelection() {
        textSelection.reset()
    }

    @discardableResult func copySelectedText() -> Bool {
        guard hasTextSelection else { return false }
        return copyRecognizedText(textSelection.selectedText, successMessage: "已复制选中文字")
    }

    @discardableResult func selectAllRecognizedText() -> Bool {
        guard isTextSelectionActive, textSelection.selectAll() else { return false }
        feedback = "已全选文字 · ⌘C 或右键复制"
        needsDisplay = true
        return true
    }

    @discardableResult func copyAllRecognizedText() -> Bool {
        guard isTextSelectionActive else { return false }
        return copyRecognizedText(textSelection.allText, successMessage: "已复制全部文字")
    }

    func textSelectionMenu(at point: CGPoint) -> NSMenu? {
        guard isTextSelectionActive, let rect = textSelectionImageRect,
              selectionPath.contains(point), textSelection.hasRecognizedText else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ selector: Selector, key: String = "", tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = key.isEmpty ? [] : .command
            item.target = self
            item.tag = tag
        }
        if textSelection.hasSelection {
            add("复制选中文字", #selector(copySelectedTextMenuAction(_:)), key: "c")
            add("全选文字", #selector(selectAllRecognizedTextMenuAction(_:)), key: "a")
            add("复制全部文字", #selector(copyAllRecognizedTextMenuAction(_:)))
            return menu
        }
        guard let lineIndex = textSelection.hitLineIndex(at: point, in: rect) else { return nil }
        add("复制此行文字", #selector(copyRecognizedLineMenuAction(_:)), tag: lineIndex)
        add("全选文字", #selector(selectAllRecognizedTextMenuAction(_:)), key: "a")
        add("复制全部文字", #selector(copyAllRecognizedTextMenuAction(_:)))
        return menu
    }

    @discardableResult
    private func copyRecognizedText(_ text: String, successMessage: String) -> Bool {
        guard !text.isEmpty else { return false }
        let copied = onCopySelectedText?(text) ?? false
        feedback = copied ? successMessage : "写入剪贴板失败"
        needsDisplay = true
        return copied
    }

    @objc private func copySelectedTextMenuAction(_ sender: Any?) { _ = copySelectedText() }
    @objc private func selectAllRecognizedTextMenuAction(_ sender: Any?) { _ = selectAllRecognizedText() }
    @objc private func copyAllRecognizedTextMenuAction(_ sender: Any?) { _ = copyAllRecognizedText() }
    @objc private func copyRecognizedLineMenuAction(_ sender: NSMenuItem) {
        guard isTextSelectionActive, let text = textSelection.lineText(at: sender.tag) else { return }
        _ = copyRecognizedText(text, successMessage: "已复制此行文字")
    }
}
