import AppKit
import CoreImage
import Combine

enum MarkTool: String, CaseIterable, Identifiable {
    case select, rectangle, ellipse, pen, arrow, text, number, redact, mosaic, crop
    var id: String { rawValue }
    var title: String {
        switch self { case .select: "选择"; case .rectangle: "矩形"; case .ellipse: "椭圆"; case .pen: "画笔"; case .arrow: "箭头"; case .text: "文字"; case .number: "序号"; case .redact: "遮挡"; case .mosaic: "涂抹"; case .crop: "裁剪" }
    }
    var symbol: String {
        switch self { case .select: "cursorarrow"; case .rectangle: "rectangle"; case .ellipse: "circle"; case .pen: "pencil"; case .arrow: "arrow.up.right"; case .text: "textformat"; case .number: "1.circle"; case .redact: "square.fill"; case .mosaic: "paintbrush.pointed.fill"; case .crop: "crop" }
    }
}

enum ObscureStyle: String, CaseIterable, Identifiable, Sendable {
    case mosaic, blur, solid
    var id: String { rawValue }
    var title: String { switch self { case .mosaic: "马赛克"; case .blur: "模糊"; case .solid: "实色" } }
}
enum ObscureShape: String, CaseIterable, Identifiable {
    case brush, rectangle
    var id: String { rawValue }
    var title: String { self == .brush ? "画笔" : "矩形" }
}

struct ImageMark {
    let id = UUID()
    let tool: MarkTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text: String = ""
    var fontSize: CGFloat? = nil
    var textBoxWidth: CGFloat? = nil
    var textBoxHeight: CGFloat? = nil // Minimum height; text is never truncated to fit.
    var textBoxMaxWidth: CGFloat? = nil // Automatic wrapping limit in asset pixels.
    var textAutoSize = false // Existing marks retain their established wrapping width.
    var textBold = false
    var textScale: CGFloat = 1
    var textRotation: CGFloat = 0 // Clockwise degrees in flipped image coordinates.
    var numberDiameter: CGFloat? = nil
    var obscureStyle: ObscureStyle = .mosaic
    var obscureShape: ObscureShape = .rectangle
    var strength: CGFloat = 50
    /// Asset pixels per control point when the mark was drawn, so a later
    /// width change uses the same scale as the original stroke.
    var widthScale: CGFloat = 1
    var isBrush: Bool { tool == .pen || (tool == .mosaic && obscureShape == .brush) }
    func translated(by offset: CGPoint) -> Self {
        guard offset != .zero else { return self }
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
        return copy
    }
    var rect: CGRect {
        let first = points.first ?? .zero, last = points.last ?? first
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(first.x-last.x), height: abs(first.y-last.y))
    }
}

/// Annotation sizes remembered between captures, in points.
struct AnnotationDefaults: Equatable {
    /// Slider ranges: dragging below 0.5 pt is not useful.
    static let lineWidthRange: ClosedRange<CGFloat> = 0.5...20
    static let brushSizeRange: ClosedRange<CGFloat> = 2...160
    static let numberDiameterRange: ClosedRange<CGFloat> = 8...120
    static let fontSizeRange: ClosedRange<CGFloat> = 8...96
    /// Typed values are not limited to the slider range; one decimal place.
    static let inputRange: ClosedRange<CGFloat> = 0.1...999
    static func normalized(_ value: CGFloat) -> CGFloat {
        min(inputRange.upperBound, max(inputRange.lowerBound, (value * 10).rounded() / 10))
    }
    /// Each stroke tool keeps its own width: shapes (rectangle and ellipse),
    /// pen and arrow. Changing one never changes another.
    var shapeLineWidth: CGFloat = 5
    var penLineWidth: CGFloat = 5
    var arrowLineWidth: CGFloat = 5
    var brushSize: CGFloat = 28
    var numberDiameter: CGFloat = 30
    func lineWidth(forFamily family: Int) -> CGFloat {
        switch family { case 1: penLineWidth; case 2: arrowLineWidth; default: shapeLineWidth }
    }
    mutating func setLineWidth(_ width: CGFloat, forFamily family: Int) {
        switch family { case 1: penLineWidth = width; case 2: arrowLineWidth = width; default: shapeLineWidth = width }
    }
    var clamped: AnnotationDefaults {
        AnnotationDefaults(shapeLineWidth: Self.normalized(shapeLineWidth), penLineWidth: Self.normalized(penLineWidth),
                           arrowLineWidth: Self.normalized(arrowLineWidth), brushSize: Self.normalized(brushSize),
                           numberDiameter: Self.normalized(numberDiameter))
    }
}

@MainActor final class ImageDocument: ObservableObject {
    @Published private(set) var image: CGImage
    @Published private(set) var marks: [ImageMark] = []
    @Published private(set) var revision = 0
    /// Switching tools shows that tool's own stroke width in `lineWidth`.
    @Published var tool = MarkTool.select {
        didSet {
            if tool != oldValue {
                endLiveAdjustment()
                showWidthOfCurrentTool()
            }
        }
    }
    @Published var color: NSColor = .systemRed
    /// The stroke width of the current tool only. Changing it updates that
    /// tool's remembered width and restyles the most recent mark of the same
    /// family (shape, pen or arrow), as one undo step per adjustment.
    @Published var lineWidth: CGFloat = 5 {
        didSet {
            guard lineWidth != oldValue, !syncingWidth else { return }
            if let family = Self.strokeFamily(tool) { strokeWidths.setLineWidth(lineWidth, forFamily: family) }
            adjustLastStrokeWidth(); onAnnotationDefaultsChange?()
        }
    }
    /// Remembered widths per stroke family; `lineWidth` mirrors the current one.
    private var strokeWidths = AnnotationDefaults()
    private var syncingWidth = false
    private func showWidthOfCurrentTool() {
        guard let family = Self.strokeFamily(tool) else { return }
        let width = strokeWidths.lineWidth(forFamily: family)
        guard width != lineWidth else { return }
        syncingWidth = true; lineWidth = width; syncingWidth = false
    }
    @Published var text = "" // Kept for legacy callers; text is entered on the image.
    @Published var fontSize: CGFloat = 24
    @Published var textBold = false
    /// Changing the size also restyles the most recent number label.
    @Published var numberDiameter: CGFloat = 30 { didSet { if numberDiameter != oldValue { adjustLastNumberDiameter(); onAnnotationDefaultsChange?() } } }
    @Published var brushSize: CGFloat = 28 { didSet { if brushSize != oldValue { onAnnotationDefaultsChange?() } } }
    /// Called when a persisted annotation default changes.
    var onAnnotationDefaultsChange: (() -> Void)?
    var annotationDefaults: AnnotationDefaults {
        var defaults = strokeWidths; defaults.brushSize = brushSize; defaults.numberDiameter = numberDiameter
        return defaults
    }
    /// Applies saved defaults without restyling any existing mark.
    func applyAnnotationDefaults(_ defaults: AnnotationDefaults) {
        let notify = onAnnotationDefaultsChange
        onAnnotationDefaultsChange = nil; suppressLiveAdjust = true
        defer { suppressLiveAdjust = false; onAnnotationDefaultsChange = notify }
        strokeWidths = defaults; brushSize = defaults.brushSize; numberDiameter = defaults.numberDiameter
        if let family = Self.strokeFamily(tool) { syncingWidth = true; lineWidth = defaults.lineWidth(forFamily: family); syncingWidth = false }
    }
    private var suppressLiveAdjust = false
    /// Further changes in a continuous size adjustment join the same undo step.
    private var liveAdjustMarkID: UUID?
    private var lastSizeScrollTime: TimeInterval?
    /// Ends the current adjustment, so the next change is its own undo step.
    func endLiveAdjustment() {
        liveAdjustMarkID = nil
        lastSizeScrollTime = nil
    }
    /// The latest mark while a size adjustment is restyling it. Views draw it
    /// separately so a slider drag does not re-render every other annotation.
    var liveAdjustedMark: ImageMark? {
        guard let id = liveAdjustMarkID, let last = marks.last, last.id == id else { return nil }
        return last
    }
    static func strokeFamily(_ tool: MarkTool) -> Int? {
        switch tool { case .rectangle, .ellipse: 0; case .pen: 1; case .arrow: 2; default: nil }
    }
    private func restyleLastMark(_ apply: (inout ImageMark) -> Void) {
        guard let last = marks.last else { return }
        var updated = last; apply(&updated)
        guard updated.width != last.width || updated.numberDiameter != last.numberDiameter else { return }
        if liveAdjustMarkID != last.id { snapshot(); liveAdjustMarkID = last.id }
        marks[marks.count - 1] = updated
        changed()
    }
    private func adjustLastStrokeWidth() {
        guard !suppressLiveAdjust, let last = marks.last, let family = Self.strokeFamily(last.tool),
              family == Self.strokeFamily(tool) else { return }
        let width = lineWidth * last.widthScale
        guard abs(width - last.width) > 0.0001 else { return }
        restyleLastMark { $0.width = width }
    }
    private func adjustLastNumberDiameter() {
        guard !suppressLiveAdjust, let last = marks.last, last.tool == .number, tool == .number else { return }
        let diameter = numberDiameter * last.widthScale
        guard abs(diameter - (last.numberDiameter ?? 0)) > 0.0001 else { return }
        restyleLastMark { $0.numberDiameter = diameter }
    }
    @Published var obscureStyle: ObscureStyle = .mosaic
    @Published var obscureShape: ObscureShape = .brush
    @Published var obscureStrength: CGFloat = 50
    var usesObscureBrush: Bool { tool == .mosaic && obscureShape == .brush }

    func adjustAnnotationSize(with event: NSEvent) -> Bool {
        if !event.phase.intersection([.ended, .cancelled]).isEmpty, lastSizeScrollTime != nil {
            endLiveAdjustment()
        }
        let delta = event.scrollingDeltaY
        guard event.momentumPhase.isEmpty, delta.isFinite, delta != 0,
              abs(delta) >= abs(event.scrollingDeltaX) else { return false }
        let keyPath: ReferenceWritableKeyPath<ImageDocument, CGFloat>
        let range: ClosedRange<CGFloat>
        let step: CGFloat
        switch tool {
        case .rectangle, .ellipse, .pen, .arrow:
            (keyPath, range, step) = (\.lineWidth, AnnotationDefaults.lineWidthRange, 0.5)
        case .number:
            (keyPath, range, step) = (\.numberDiameter, AnnotationDefaults.numberDiameterRange, 1)
        case .text:
            (keyPath, range, step) = (\.fontSize, AnnotationDefaults.fontSizeRange, 1)
        case .mosaic where usesObscureBrush:
            (keyPath, range, step) = (\.brushSize, AnnotationDefaults.brushSizeRange, 2)
        default: return false
        }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let ticks = event.hasPreciseScrollingDeltas ? delta / 8 : delta
        let change = min(6, max(-6, ticks * direction)) * step
        let current = self[keyPath: keyPath]
        // A manually entered value outside the slider range may move back toward it.
        let lower = min(current, range.lowerBound), upper = max(current, range.upperBound)
        let size = AnnotationDefaults.normalized(min(upper, max(lower, current + change)))
        guard size != current else { return true }
        // A physical wheel does not send phase changes, so group nearby ticks.
        let continuesScroll = lastSizeScrollTime.map { (0...0.3).contains(event.timestamp - $0) } ?? false
        if event.phase.contains(.began) || !continuesScroll { endLiveAdjustment() }
        self[keyPath: keyPath] = size
        lastSizeScrollTime = event.timestamp
        return true
    }

    private var numberBase = 0
    var nextNumber: Int { (marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? numberBase) + 1 }
    func makeMark(at point: CGPoint, pixelScale: CGFloat = 1) -> ImageMark {
        var mark = ImageMark(tool: tool, points: [point, point], color: color, width: (tool == .mosaic ? brushSize : lineWidth) * pixelScale)
        mark.widthScale = pixelScale
        mark.fontSize = fontSize * pixelScale; mark.textBold = textBold
        if tool == .text { mark.textAutoSize = true }
        mark.numberDiameter = numberDiameter * pixelScale
        if tool == .number { mark.text = String(nextNumber) }
        mark.obscureStyle = obscureStyle; mark.obscureShape = obscureShape; mark.strength = obscureStrength
        return mark
    }
    var onMutation: (() -> Void)?
    @Published var commitPendingText: (() -> Void)?
    private typealias EditState = (image: CGImage, marks: [ImageMark], numberBase: Int)
    private var editState: EditState {
        get { (image, marks, numberBase) }
        set { (image, marks, numberBase) = newValue }
    }
    private var undoStates: [EditState] = []
    private var redoStates: [EditState] = []
    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }
    var size: CGSize { CGSize(width: image.width, height: image.height) }
    init(image: CGImage) { self.image = image }
    private func snapshot() { endLiveAdjustment(); undoStates.append(editState); if undoStates.count > 100 { undoStates.removeFirst() }; redoStates.removeAll() }
    private func changed() { revision += 1; onMutation?() }
    func append(_ mark: ImageMark) { append(contentsOf: [mark]) }
    func append(contentsOf additions: [ImageMark]) {
        guard !additions.isEmpty else { return }
        snapshot(); marks.append(contentsOf: additions); changed()
    }
    func replace(_ mark: ImageMark) { guard let index = marks.firstIndex(where: { $0.id == mark.id }) else { return }; snapshot(); marks[index] = mark; changed() }
    func remove(id: UUID) { guard marks.contains(where: { $0.id == id }) else { return }; snapshot(); marks.removeAll { $0.id == id }; changed() }
    func undo() { commitPendingText?(); endLiveAdjustment(); guard let state = undoStates.popLast() else { return }; redoStates.append(editState); editState = state; changed() }
    func redo() { commitPendingText?(); endLiveAdjustment(); guard let state = redoStates.popLast() else { return }; undoStates.append(editState); editState = state; changed() }

    // Clearing a presentation must not expose masked content in subsequent frames.
    func clearRecordingMarks() {
        let masks = marks.filter { $0.tool == .mosaic || $0.tool == .redact }
        guard masks.count != marks.count else { return }
        snapshot()
        numberBase = nextNumber - 1
        marks = masks
        changed()
    }
    func crop(_ rect: CGRect) {
        guard let cropped = flattened(in: rect), cropped.width >= 2, cropped.height >= 2 else { return }
        snapshot(); image = cropped; marks.removeAll(); changed()
    }
    @discardableResult func refreshBackground(_ replacement: CGImage) -> Bool {
        guard replacement.width == image.width, replacement.height == image.height else { return false }
        replaceBackground(replacement, shiftingMarksBy: .zero)
        changed(); return true
    }
    // A scroll capture may grow above or to the left of the original image.
    // History edits the annotations only, never the length of the screenshot.
    func replaceBackground(_ replacement: CGImage, shiftingMarksBy offset: CGPoint) {
        func shifted(_ marks: [ImageMark]) -> [ImageMark] {
            offset == .zero ? marks : marks.map { $0.translated(by: offset) }
        }
        image = replacement
        if offset != .zero { marks = shifted(marks) }
        undoStates = undoStates.map { (replacement, shifted($0.marks), $0.numberBase) }
        redoStates = redoStates.map { (replacement, shifted($0.marks), $0.numberBase) }
    }
    func resetAnnotations(on background: CGImage) {
        endLiveAdjustment()
        image = background
        undoStates.removeAll()
        redoStates.removeAll()
        numberBase = 0
        marks.removeAll()
        changed()
    }
    func flattened() -> CGImage? { marks.isEmpty ? image : ImageRenderer.render(image: image, marks: marks) }
    func flattened(in rect: CGRect) -> CGImage? {
        ImageRenderer.renderSlice(image: image, marks: marks, rect: rect)
    }
}

@MainActor enum ImageRenderer {
    // Walk back through compositing order. A mask needs the complete underlying
    // patch, including intersecting earlier masks, to preserve blur and cell alignment.
    static func renderSlice(image: CGImage, marks: [ImageMark], rect: CGRect) -> CGImage? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let target = rect.integral.intersection(full)
        guard !target.isEmpty else { return nil }
        guard !marks.isEmpty else { return image.cropping(to: target) }
        var area = target
        var visible: [ImageMark] = []
        for mark in marks.reversed() {
            let extent = ImageRenderer.paintedBounds(mark)
            guard extent.intersects(area) else { continue }
            visible.append(mark)
            if mark.tool == .mosaic { area = area.union(extent.integral).intersection(full) }
        }
        guard let slice = image.cropping(to: area) else { return nil }
        let offset = CGPoint(x: -area.minX, y: -area.minY)
        let layers = visible.reversed().map { $0.translated(by: offset) }
        guard let flat = layers.isEmpty ? slice : ImageRenderer.render(image: slice, marks: layers) else { return nil }
        guard area != target else { return flat }
        return flat.cropping(to: target.offsetBy(dx: -area.minX, dy: -area.minY))
    }

    static func render(image: CGImage, marks: [ImageMark], coordinateSize: CGSize? = nil) -> CGImage? {
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        c.translateBy(x: 0, y: CGFloat(image.height)); c.scaleBy(x: 1, y: -1)
        if let size = coordinateSize {
            let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
            for mark in marks {
                if mark.tool == .mosaic {
                    // Masks sample the composed bitmap in its own pixel coordinates.
                    var mask = mark
                    mask.points = mark.points.map { CGPoint(x: $0.x * sx, y: $0.y * sy) }
                    mask.width *= max(sx, sy)
                    draw(mask, in: c, base: image)
                } else {
                    c.saveGState()
                    c.scaleBy(x: sx, y: sy)
                    draw(mark, in: c, base: image)
                    c.restoreGState()
                }
            }
        } else {
            for mark in marks { draw(mark, in: c, base: image) }
        }
        return c.makeImage()
    }
    static func draw(_ mark: ImageMark, in c: CGContext, base: CGImage) {
        guard let start = mark.points.first else { return }
        c.saveGState(); defer { c.restoreGState() }
        c.setStrokeColor(mark.color.cgColor); c.setFillColor(mark.color.cgColor)
        c.setLineWidth(mark.width); c.setLineCap(.round); c.setLineJoin(.round)
        switch mark.tool {
        case .rectangle: c.stroke(mark.rect)
        case .ellipse: c.strokeEllipse(in: mark.rect)
        case .pen:
            c.beginPath(); c.move(to: start); for p in mark.points.dropFirst() { c.addLine(to: p) }; c.strokePath()
        case .arrow:
            guard let end = mark.points.last else { return }
            let angle = atan2(end.y-start.y, end.x-start.x), head = max(18, mark.width * 4)
            c.move(to: start); c.addLine(to: end); c.strokePath()
            c.move(to: CGPoint(x: end.x-head*cos(angle-0.5), y: end.y-head*sin(angle-0.5))); c.addLine(to: end); c.addLine(to: CGPoint(x: end.x-head*cos(angle+0.5), y: end.y-head*sin(angle+0.5))); c.strokePath()
        case .redact: c.setFillColor(NSColor.black.cgColor); c.fill(mark.rect)
        case .mosaic: drawObscure(mark, in: c, base: base)
        case .text:
            let box = textBounds(mark)
            c.saveGState()
            c.translateBy(x:box.midX,y:box.midY); c.rotate(by:mark.textRotation * .pi / 180)
            c.scaleBy(x:mark.textScale,y:mark.textScale); c.translateBy(x:-box.midX,y:-box.midY)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            (mark.text as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: textAttributes(mark))
            NSGraphicsContext.restoreGraphicsState(); c.restoreGState()
        case .number:
            let rect = numberBounds(mark)
            c.setFillColor(mark.color.cgColor); c.fillEllipse(in: rect)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            var font = NSFont.systemFont(ofSize: (mark.numberDiameter ?? max(26, mark.width*7)) * 0.53, weight: .semibold)
            let measured = (mark.text as NSString).size(withAttributes: [.font: font])
            if measured.width > rect.width*0.72 { font = NSFont.systemFont(ofSize: font.pointSize*rect.width*0.72/measured.width, weight: .semibold) }
            let rgb = mark.color.usingColorSpace(.sRGB) ?? .systemRed
            let foreground: NSColor = rgb.redComponent*0.2126+rgb.greenComponent*0.7152+rgb.blueComponent*0.0722 > 0.78 ? .black : .white
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
            let size = (mark.text as NSString).size(withAttributes: attributes)
            (mark.text as NSString).draw(at: CGPoint(x: rect.midX-size.width/2, y: rect.midY-size.height/2), withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        case .select, .crop: break
        }
    }
    static func textAttributes(_ mark: ImageMark) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byWordWrapping
        return [.font: NSFont.systemFont(ofSize: mark.fontSize ?? max(18, mark.width * 5), weight: mark.textBold ? .semibold : .regular), .foregroundColor: mark.color, .paragraphStyle: paragraph]
    }
    static func textBounds(_ mark: ImageMark) -> CGRect {
        if mark.textAutoSize {
            let attributes = textAttributes(mark)
            let measurementText = mark.text.isEmpty ? " " : mark.text.hasSuffix("\n") ? mark.text+" " : mark.text
            let measured = (measurementText as NSString).boundingRect(with:CGSize(width:100_000,height:100_000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attributes)
            let font = attributes[.font] as! NSFont
            return CGRect(origin:mark.points.first ?? .zero,size:CGSize(width:max(28,ceil(measured.width)+4),height:max(ceil(font.ascender-font.descender+font.leading)+4,ceil(measured.height)+4)))
        }
        let wrapWidth = max(1, mark.textBoxWidth ?? 10_000)
        let size = (mark.text as NSString).boundingRect(with: CGSize(width: wrapWidth, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: textAttributes(mark)).size
        // Drawing into the measured glyph width can reflow the final word.
        // Keep the actual editable box width for both measurement and export.
        let width = mark.textBoxWidth.map { max(1, $0) } ?? max(1, ceil(size.width))
        let height = max(1, ceil(size.height), mark.textBoxHeight ?? 0)
        return CGRect(origin: mark.points.first ?? .zero, size: CGSize(width: width, height: height))
    }
    static func textGeometry(_ mark:ImageMark) -> TextTransformGeometry {
        TextTransformGeometry(box:textBounds(mark),scale:mark.textScale,angle:mark.textRotation)
    }
    static func textVisualBounds(_ mark:ImageMark) -> CGRect { textGeometry(mark).visualBounds }
    static func textHitTest(_ mark:ImageMark,point:CGPoint,tolerance:CGFloat = 0) -> Bool {
        let geometry = textGeometry(mark)
        return geometry.box.insetBy(dx:-tolerance/max(0.01,geometry.scale),dy:-tolerance/max(0.01,geometry.scale)).contains(geometry.inverse(point))
    }
    static func numberBounds(_ mark: ImageMark) -> CGRect {
        let diameter = mark.numberDiameter ?? max(26, mark.width * 7)
        let size = numberBadgeWidth(diameter: diameter, digitCount: mark.text.count)
        let origin = mark.points.first ?? .zero
        return CGRect(x: origin.x-size/2, y: origin.y-size/2, width: size, height: size)
    }
    static func numberBadgeWidth(diameter: CGFloat, digitCount: Int) -> CGFloat {
        max(diameter, diameter * (0.40 * CGFloat(max(1, digitCount)) + 0.35))
    }
    static func paintedBounds(_ mark: ImageMark) -> CGRect {
        switch mark.tool {
        case .text: return textVisualBounds(mark).insetBy(dx: -2, dy: -2)
        case .number: return numberBounds(mark).insetBy(dx: -2, dy: -2)
        case .mosaic: return obscurePath(mark)?.boundingBoxOfPath ?? .null
        default:
            guard let first = mark.points.first else { return .null }
            let extent = mark.points.reduce(CGRect(origin: first, size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
            let reach = mark.tool == .arrow ? max(18, mark.width * 4) + 4 : mark.width / 2 + 2
            return extent.insetBy(dx: -reach, dy: -reach)
        }
    }

    static func obscurePath(_ mark: ImageMark) -> CGPath? {
        let path = CGMutablePath()
        if mark.obscureShape == .brush {
            guard let first = mark.points.first else { return nil }
            if mark.points.allSatisfy({ $0 == first }) {
                path.addEllipse(in: CGRect(x: first.x-mark.width/2, y: first.y-mark.width/2, width: mark.width, height: mark.width))
            } else {
                let stroke = CGMutablePath(); stroke.move(to: first)
                for point in mark.points.dropFirst() { stroke.addLine(to: point) }
                return stroke.copy(strokingWithWidth: mark.width, lineCap: .round, lineJoin: .round, miterLimit: 2)
            }
        } else { path.addRect(mark.rect) }
        return path
    }

    private static let ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private static func drawObscure(_ mark: ImageMark, in c: CGContext, base: CGImage) {
        guard let path = obscurePath(mark) else { return }
        let imageBounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let area = path.boundingBoxOfPath.integral.intersection(imageBounds)
        guard !area.isEmpty else { return }
        c.addPath(path); c.clip()
        if mark.obscureStyle == .solid { c.setFillColor(mark.color.cgColor); c.fill(area); return }
        // Read the already composed image, never the original underneath earlier masks.
        // Only process the affected bounding rectangle rather than a full-screen blur.
        guard let composed = c.makeImage(), let piece = composed.cropping(to: area) else { return }
        let strength = min(100, max(1, mark.strength))
        var processed: CGImage?
        if mark.obscureStyle == .blur {
            let input = CIImage(cgImage: piece)
            let blurred = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1 + strength * 0.30]).cropped(to: input.extent)
            processed = ciContext.createCGImage(blurred, from: input.extent)
        } else {
            let cell = 3 + strength * 0.45
            if let tiny = CGContext(data: nil, width: max(1, Int(area.width/cell)), height: max(1, Int(area.height/cell)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                tiny.interpolationQuality = .medium; tiny.draw(piece, in: CGRect(x: 0, y: 0, width: tiny.width, height: tiny.height)); processed = tiny.makeImage()
            }
            c.interpolationQuality = .none
        }
        if let processed { c.translateBy(x: area.minX, y: area.maxY); c.scaleBy(x: 1, y: -1); c.draw(processed, in: CGRect(origin: .zero, size: area.size)) }
    }

}

struct ImageCanvas: NSViewRepresentable {
    @ObservedObject var document: ImageDocument
    func makeNSView(context: Context) -> CanvasView { CanvasView(document: document) }
    func updateNSView(_ view: CanvasView, context: Context) { view.document = document; view.needsDisplay = true }
}

import SwiftUI

@MainActor final class CanvasView: NSView {
    var document: ImageDocument { didSet { if oldValue !== document { textEditor.commit(); connectDocument() } } }
    private var current: ImageMark?
    private var shapeResize = ShapeAnnotationResize()
    private let editingSelection = AnnotationSelection()
    private var penStroke = PenStrokeConstraint()
    private var toolCursor = AnnotationCursor()
    private let scrollCapture: Bool
    private var panStart: (mouse: CGPoint, origin: CGPoint)?
    private var fittedRect: CGRect = .zero
    private var imageRect: CGRect { scrollCapture ? bounds : fittedRect }
    var pickColor: ((CGPoint) -> Void)?
    private var observation: AnyCancellable?
    private var tracking: NSTrackingArea?
    private lazy var textEditor = AnnotationTextEditor(host: self, document: document)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { scrollCapture || super.needsPanelToBecomeKey }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { scrollCapture || super.acceptsFirstMouse(for: event) }
    init(document: ImageDocument, scrollCapture: Bool = false) {
        self.document = document
        self.scrollCapture = scrollCapture
        super.init(frame: .zero)
        connectDocument()
    }
    required init?(coder: NSCoder) { nil }
    func cancelPendingAnnotation() -> Bool {
        if textEditor.isEditing { textEditor.cancel() }
        else if shapeResize.isResizing { shapeResize.cancel() }
        else if editingSelection.isDragging { editingSelection.clear() }
        else if panStart != nil { panStart = nil }
        else if current != nil { current = nil }
        else { return false }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        return true
    }
    private func connectDocument() {
        editingSelection.clear()
        current = nil
        shapeResize.cancel()
        toolCursor = AnnotationCursor()
        textEditor = AnnotationTextEditor(host: self, document: document)
        textEditor.onChange = { [weak self] in self?.needsDisplay = true }
        observation = document.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.editingSelection.validate()
                if self.document.tool != .text { self.textEditor.commit() }
                self.needsDisplay = true; self.window?.invalidateCursorRects(for: self)
            }
        }
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area; super.updateTrackingAreas()
    }
    private var canvasCursor: NSCursor {
        if pickColor != nil { return .crosshair }
        if scrollCapture && document.tool == .select { return panStart == nil ? .openHand : .closedHand }
        return toolCursor.cursor(document: document, pending: current)
    }
    override func resetCursorRects() {
        if !imageRect.isEmpty { addCursorRect(imageRect, cursor: canvasCursor) }
        if let rect = shapeHandlesRect {
            for region in ShapeResizeGeometry.cursorRegions(in: rect) { addCursorRect(region.rect, cursor: region.handle.cursor) }
        }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { toolCursor.moved(to: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        toolCursor.moved(to: point)
        if let rect = shapeHandlesRect, let handle = ShapeResizeGeometry.handle(at: point, in: rect) {
            handle.cursor.set()
        } else if let cursor = editingSelection.cursor(at: point, transform: assetToView) {
            cursor.set()
        } else if imageRect.contains(point), !textEditor.isEditing {
            canvasCursor.set()
        }
    }
    override func scrollWheel(with event: NSEvent) {
        if scrollCapture && !event.modifierFlags.contains(.command) {
            if current == nil && !shapeResize.isResizing { super.scrollWheel(with: event) }
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard current == nil, !shapeResize.isResizing, !textEditor.isEditing, imageRect.contains(point),
              document.adjustAnnotationSize(with: event) else {
            super.scrollWheel(with: event)
            return
        }
        window?.invalidateCursorRects(for: self)
        toolCursor.cursor(document: document, pending: nil).set()
    }
    private var assetToView: CGAffineTransform {
        CGAffineTransform(a: imageRect.width / document.size.width, b: 0, c: 0,
                          d: imageRect.height / document.size.height, tx: imageRect.minX, ty: imageRect.minY)
    }
    private var shapeHandlesRect: CGRect? {
        guard current == nil, !textEditor.isEditing else { return nil }
        return shapeResize.handlesRect(in: document, assetToView: assetToView, bounds: imageRect)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill(); dirtyRect.fill()
        if !scrollCapture {
            let factor = min(max(1, bounds.width-40)/document.size.width, max(1, bounds.height-150)/document.size.height, 1)
            let size = CGSize(width: document.size.width * factor, height: document.size.height * factor)
            fittedRect = CGRect(x: (bounds.width-size.width)/2, y: (bounds.height-100-size.height)/2, width: size.width, height: size.height)
        }
        let resizedShape = shapeResize.draft(in: document)
        var marks = document.marks.filter { $0.id != textEditor.editingMarkID && $0.id != resizedShape?.id }
        if let resizedShape { marks.append(resizedShape) }
        if let draft = editingSelection.draft, let i = marks.firstIndex(where: { $0.id == draft.id }) {
            marks[i] = draft
        }
        if let current, current.tool != .crop { marks.append(current) }
        if scrollCapture {
            drawVisibleImage(in: dirtyRect, marks: marks)
        } else if let flat = marks.isEmpty ? document.image : ImageRenderer.render(image: document.image, marks: marks) {
            NSImage(cgImage: flat, size: document.size).draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if let current, current.tool == .crop {
            let scale = imageRect.width / document.size.width
            let r = CGRect(x: imageRect.minX+current.rect.minX*scale, y: imageRect.minY+current.rect.minY*scale, width: current.rect.width*scale, height: current.rect.height*scale)
            NSColor.controlAccentColor.setStroke(); let path = NSBezierPath(rect: r); path.lineWidth = 2; path.stroke()
        }
        if let rect = shapeHandlesRect { ShapeResizeGeometry.drawHandles(in: rect) }
        editingSelection.draw(transform: assetToView)
    }
    // Flatten only the visible slice during a drag. Include whole intersecting
    // masks so their blur edges and mosaic cells stay fixed while scrolling.
    private func drawVisibleImage(in dirtyRect: CGRect, marks: [ImageMark]) {
        let full = CGRect(origin: .zero, size: document.size)
        let area = dirtyRect.intersection(visibleRect).applying(assetToView.inverted()).integral.intersection(full)
        guard !area.isEmpty else { return }
        guard let flat = ImageRenderer.renderSlice(image: document.image, marks: marks, rect: area) else { return }
        NSImage(cgImage: flat, size: area.size).draw(in: area.applying(assetToView), from: .zero,
            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    override func keyDown(with event: NSEvent) {
        if editingSelection.handle(event, transform: assetToView, bounds: imageRect) { needsDisplay = true; return }
        if event.keyCode == 53, shapeResize.isResizing {
            shapeResize.cancel(); window?.invalidateCursorRects(for: self); needsDisplay = true
            return
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" { if event.modifierFlags.contains(.shift) { document.redo() } else { document.undo() }; needsDisplay = true; return }
        super.keyDown(with:event)
    }
    @objc func undo(_ sender: Any?) { textEditor.commit(); document.undo(); needsDisplay = true }
    @objc func redo(_ sender: Any?) { textEditor.commit(); document.redo(); needsDisplay = true }
    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(document.size.width, max(0, (p.x-imageRect.minX)*document.size.width/imageRect.width)), y: min(document.size.height, max(0, (p.y-imageRect.minY)*document.size.height/imageRect.height)))
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard !textEditor.isEditing, pickColor == nil else { return nil }
        window?.makeFirstResponder(self)
        needsDisplay = true
        return editingSelection.menu(at: convert(event.locationInWindow, from: nil), in: document,
                                     transform: assetToView, bounds: imageRect)
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        textEditor.commit()
        if let pickColor { pickColor(point(event)); return }
        if editingSelection.begin(at: location, in: document, transform: assetToView, bounds: imageRect) {
            window?.makeFirstResponder(self); needsDisplay = true
            return
        }
        needsDisplay = true
        if scrollCapture, document.tool == .select, let scroll = enclosingScrollView {
            window?.makeFirstResponder(self)
            panStart = (event.locationInWindow, scroll.contentView.bounds.origin)
            NSCursor.closedHand.set()
            return
        }
        if shapeResize.begin(at: location, in: document, assetToView: assetToView, bounds: imageRect) {
            window?.makeFirstResponder(self)
            return
        }
        guard document.tool != .select, imageRect.contains(location) else { return }
        window?.makeFirstResponder(self)
        if document.tool == .text {
            textEditor.begin(at: location, pixelScale: document.size.width/imageRect.width, allowedRect: imageRect, imageOrigin: imageRect.origin); return
        }
        current = document.makeMark(at: point(event), pixelScale: document.size.width/imageRect.width)
        if current?.tool == .pen {
            penStroke = PenStrokeConstraint()
            penStroke.setShift(event.modifierFlags.contains(.shift), lastPoint: current?.points.last)
        }
        if current?.tool == .number {
            toolCursor.cursor(document: document, pending: current).set()
            window?.invalidateCursorRects(for: self)
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        if editingSelection.isDragging {
            editingSelection.update(at: convert(event.locationInWindow, from: nil), transform: assetToView,
                                    shift: event.modifierFlags.contains(.shift))
            needsDisplay = true
            return
        }
        if let start = panStart, let scroll = enclosingScrollView {
            let clip = scroll.contentView
            let x = start.origin.x - (event.locationInWindow.x - start.mouse.x)
            let y = start.origin.y + (event.locationInWindow.y - start.mouse.y)
            clip.scroll(to: CGPoint(x: max(0, min(bounds.width - clip.bounds.width, x)),
                                    y: max(0, min(bounds.height - clip.bounds.height, y))))
            scroll.reflectScrolledClipView(clip)
            return
        }
        guard shapeResize.isResizing || current != nil else { return }
        if shapeResize.isResizing {
            shapeResize.update(at: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
        } else if current?.tool == .pen {
            updatePen(with: event)
        } else if current?.isBrush == true {
            current?.points.append(point(event))
        } else {
            current?.points[1] = point(event)
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if editingSelection.isDragging {
            editingSelection.update(at: convert(event.locationInWindow, from: nil), transform: assetToView,
                                    shift: event.modifierFlags.contains(.shift))
            editingSelection.finish(); needsDisplay = true
            return
        }
        if panStart != nil { panStart = nil; canvasCursor.set(); return }
        if shapeResize.isResizing {
            shapeResize.update(at: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
            if let mark = shapeResize.finish(in: document) { document.replace(mark) }
            window?.invalidateCursorRects(for: self); needsDisplay = true
            return
        }
        if current?.tool == .pen { updatePen(with: event) }
        guard var mark = current else { return }; current = nil
        let location = convert(event.locationInWindow, from: nil)
        toolCursor.didPlace(mark, at: location)
        if !mark.isBrush { mark.points[1] = point(event) }
        if mark.tool == .crop { document.crop(mark.rect) }
        else if mark.tool == .number || mark.tool == .mosaic || (mark.tool == .pen && mark.points.count > 2) || mark.rect.width > 1 || mark.rect.height > 1 { document.append(mark) }
        if mark.tool == .number, imageRect.contains(location) { toolCursor.cursor(document: document, pending: nil).set() }
        window?.invalidateCursorRects(for: self); needsDisplay = true
    }
    override func flagsChanged(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        if shapeResize.isResizing {
            shapeResize.updateShift(shift); needsDisplay = true
        } else if current?.tool == .pen {
            penStroke.setShift(shift, lastPoint: current?.points.last)
        } else {
            super.flagsChanged(with: event)
        }
    }
    private func updatePen(with event: NSEvent) {
        let sample = point(event)
        let imageBounds = CGRect(origin: .zero, size: document.size)
        penStroke.append(sample, shift: event.modifierFlags.contains(.shift), bounds: imageBounds, to: &current!.points)
    }
}
