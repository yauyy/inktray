import AppKit
import SwiftUI
import Vision

/// Only geometry leaves the local Vision task. Neither text nor images are
/// written to disk by the privacy check.
enum SmartPrivacyDetector {
    private static let patterns = [
        // PRC resident ID (18 characters), optionally grouped by spaces.
        #"(?<![0-9])[1-9](?:[ \t]?[0-9]){16}[ \t]?[0-9Xx](?![0-9])"#,
        // Mainland, Taiwan and Hong Kong mobile numbers.
        #"(?<![0-9])(?:(?:\+?86[ \t-]?)?1[3-9](?:[ \t-]?[0-9]){9}|(?:\+?886[ \t-]?0?|0)9(?:[ \t-]?[0-9]){8}|\+?852[ \t-]?[456789](?:[ \t-]?[0-9]){7})(?![0-9])"#,
        #"(?i)[a-z0-9._%+\-]+[ \t]?@[ \t]?[a-z0-9\-]+(?:[ \t]?\.[ \t]?[a-z0-9\-]+)+(?![a-z0-9])"#,
        #"(?i)(?<![a-z0-9])[A-Z][1289][0-9]{8}(?![0-9])"#
    ].map { try! NSRegularExpression(pattern: $0) }

    static func matches(in text: String) -> [Range<String.Index>] {
        let whole = NSRange(text.startIndex..., in: text)
        var found: [Range<String.Index>] = []
        for pattern in patterns {
            for result in pattern.matches(in: text, range: whole) {
                guard var range = Range(result.range, in: text) else { continue }
                for index in found.indices.reversed() where range.overlaps(found[index]) {
                    let other = found.remove(at: index)
                    range = min(range.lowerBound, other.lowerBound)..<max(range.upperBound, other.upperBound)
                }
                found.append(range)
            }
        }
        return found
    }

    static func recognize(_ image: CGImage) throws -> [CGRect] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = SystemOCR.languages(for: "auto", supported: try request.supportedRecognitionLanguages())
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0
        let prepared = SystemOCR.preparedImage(image)
        let scale = prepared === image ? 1 : SystemOCR.preparationScale(for: image)
        let padding = prepared === image ? 0 : SystemOCR.preparationPadding
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        try VNImageRequestHandler(cgImage: prepared).perform([request])
        try Task.checkCancellation()
        var regions: [CGRect] = []
        for line in request.results ?? [] {
            guard let candidate = line.topCandidates(1).first else { continue }
            let text = candidate.string
            for match in matches(in: text) {
                // Fall back to the line when Vision cannot locate a substring.
                let box = (try? candidate.boundingBox(for: match))?.boundingBox ?? line.boundingBox
                let rect = SystemOCR.normalizedTopLeftRect(fromVisionBox: box, originalSize: size,
                    scale: scale, padding: padding)
                    .applying(CGAffineTransform(scaleX: size.width, y: size.height))
                guard !rect.isEmpty else { continue }
                let padded = rect.insetBy(dx: -max(3, rect.height * 0.23), dy: -max(2, rect.height * 0.16))
                    .integral.intersection(bounds)
                guard !padded.isEmpty, !regions.contains(padded) else { continue }
                regions.append(padded)
            }
        }
        return regions
    }
}

@MainActor private struct PrivacyBar: View {
    let scanning: Bool
    let failed: Bool
    let count: Int
    let confirm: () -> Void
    let skip: () -> Void
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if scanning {
                ProgressView().controlSize(.small)
                Text("正在检查隐私…")
            } else if failed {
                Text("检查失败，请手动核对")
                Button("重试", action: retry)
            } else {
                Text("点击框切换")
                Button("遮挡 \(count) 处", action: confirm)
                    .buttonStyle(.borderedProminent).disabled(count == 0)
                    .help("用实色遮挡选中内容（⌘Return）")
            }
            Button("跳过", action: skip).help("保留当前画面，不添加遮挡")
        }
        .controlSize(.small).font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .fixedSize()
    }
}

@MainActor final class PrivacyReview {
    private weak var view: SelectionView?
    private var bar: NSHostingView<PrivacyBar>?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var area: CGRect?
    private var revision = 0
    private var resolved = false
    private var failed = false
    private(set) var candidates: [CGRect] = []
    private var ignored = Set<Int>()
    var afterCleanScan: (() -> Void)?
    var onResolved: (() -> Void)?
    var isPending: Bool { area != nil && !resolved }
    var scanning: Bool { task != nil }

    func reset() {
        generation = UUID()
        afterCleanScan = nil
        task?.cancel(); task = nil
        bar?.removeFromSuperview(); bar = nil
        candidates.removeAll(); ignored.removeAll()
        area = nil; resolved = false; failed = false
        view?.needsDisplay = true
    }

    func approved(in view: SelectionView) -> Bool {
        !view.settings.smartPrivacyEnabled ||
            (resolved && area != nil && area == view.selectedPixelRect && revision == view.document.revision && !view.isDraggingSelection)
    }

    func prepare(in view: SelectionView, force: Bool = false) {
        guard view.settings.smartPrivacyEnabled else { return }
        guard view.isImageReady, !view.isDraggingSelection, let rect = view.selectedPixelRect,
              rect.width >= 2, rect.height >= 2 else { reset(); return }
        if !force, area == rect, revision == view.document.revision { return }
        reset()
        self.view = view
        area = rect
        revision = view.document.revision
        let token = generation
        task = Task { [weak self, weak view] in
            do {
                try await Task.sleep(for: .milliseconds(170))
                guard let view, self?.generation == token, view.selectedPixelRect == rect,
                      self?.revision == view.document.revision,
                      let image = view.document.flattened(in: rect) else {
                    if self?.generation == token { self?.showFailure() }
                    return
                }
                let worker = Task.detached(priority: .userInitiated) { try SmartPrivacyDetector.recognize(image) }
                let regions = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                  onCancel: { worker.cancel() })
                guard let self, !Task.isCancelled, self.generation == token, view.selectedPixelRect == rect,
                      self.revision == view.document.revision else { return }
                self.task = nil
                self.candidates = regions.map { $0.offsetBy(dx: rect.minX, dy: rect.minY) }
                if regions.isEmpty {
                    let next = self.afterCleanScan
                    self.resolve(message: "未发现敏感信息，请核对", restoreFocus: false)
                    next?()
                } else { self.afterCleanScan = nil; self.present() }
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.showFailure()
            }
        }
        present()
    }

    private func showFailure() {
        task = nil; failed = true; present()
    }

    private func present() {
        guard let view else { return }
        let content = PrivacyBar(scanning: scanning, failed: failed, count: candidates.count - ignored.count,
            confirm: { [weak self] in self?.confirm() },
            skip: { [weak self] in self?.skip() },
            retry: { [weak self, weak view] in if let view { self?.prepare(in: view, force: true) } })
        if let bar { bar.rootView = content }
        else {
            let host = NSHostingView(rootView: content)
            host.identifier = NSUserInterfaceItemIdentifier("capture-privacy")
            view.addSubview(host); bar = host
        }
        layout()
        view.needsDisplay = true
    }

    func layout() {
        guard let view, let bar else { return }
        bar.layoutSubtreeIfNeeded()
        let size = bar.fittingSize
        let bounds = view.bounds.insetBy(dx: 8, dy: 8)
        let s = view.selection
        let x = min(max(bounds.minX, s.midX - size.width/2), bounds.maxX - size.width)
        var obstacles = view.subviews.filter { $0 !== bar && !$0.isHidden }.map { $0.frame.insetBy(dx: -6, dy: -6) }
        obstacles += candidates.map { $0.applying(view.assetToView) }
        let positions = [s.minY - size.height - 34, s.maxY + 8, s.minY + 34, s.maxY - size.height - 8,
                         bounds.minY, bounds.maxY - size.height]
        let frames = positions.flatMap { y in
            [x, bounds.minX, bounds.maxX - size.width].map { CGRect(origin: CGPoint(x: $0, y: y), size: size) }
        }
        if let frame = frames.first(where: { f in bounds.contains(f) && !obstacles.contains { $0.intersects(f) } }) {
            bar.frame = frame.integral
        } else { bar.frame = CGRect(origin: CGPoint(x: x, y: bounds.minY), size: size) }
    }

    func draw() {
        guard let view else { return }
        for (i, box) in candidates.enumerated() {
            let r = box.applying(view.assetToView)
            let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
            NSColor.black.withAlphaComponent(0.65).setStroke(); path.lineWidth = 3; path.stroke()
            if ignored.contains(i) {
                path.setLineDash([4, 3], count: 2, phase: 0)
                NSColor.white.setStroke()
            } else {
                NSColor.systemOrange.withAlphaComponent(0.22).setFill(); path.fill()
                NSColor.systemOrange.setStroke()
            }
            path.lineWidth = 2; path.stroke()
        }
    }

    func toggle(at point: CGPoint) -> Bool {
        guard let view, let i = candidates.lastIndex(where: { $0.applying(view.assetToView).contains(point) }) else { return false }
        if !ignored.insert(i).inserted { ignored.remove(i) }
        present()
        return true
    }

    func confirm() {
        guard let view, let area, !resolved, view.selectedPixelRect == area,
              revision == view.document.revision else { return }
        let marks = candidates.enumerated().compactMap { i, r -> ImageMark? in
            guard !ignored.contains(i) else { return nil }
            var mask = ImageMark(tool: .mosaic, points: [r.origin, CGPoint(x: r.maxX, y: r.maxY)], color: .black, width: 1)
            mask.obscureShape = .rectangle
            mask.obscureStyle = .solid
            return mask
        }
        guard !marks.isEmpty else { return }
        resolved = true
        view.editingSelection.clear()
        view.document.append(contentsOf: marks)
        resolve(message: "已遮挡 \(marks.count) 处 · ⌘Z 撤销")
    }

    func skip() {
        guard let view, isPending, area == view.selectedPixelRect, revision == view.document.revision else { return }
        resolve(message: "已跳过本次隐私检查")
    }

    private func resolve(message: String, restoreFocus: Bool = true) {
        guard let view, area != nil else { return }
        let checked = area
        reset(); area = checked; resolved = true; revision = view.document.revision
        view.feedback = message; view.needsDisplay = true
        if restoreFocus && !view.hasFocusedAnnotationEditor { view.focusForKeyboard() }
        onResolved?()
    }
}
