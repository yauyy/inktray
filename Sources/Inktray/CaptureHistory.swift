import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers
import InktrayCore

struct CaptureHistorySearchIndex: Sendable {
    let normalized: String
    let compact: String
    let pinyin: String
    let initials: String

    init(text: String) {
        let lower = text.lowercased()
        normalized = lower
        compact = lower.filter { !$0.isWhitespace }
        if lower.unicodeScalars.contains(where: Self.isHan) {
            let latin = Self.toPinyin(lower)
            pinyin = latin.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            initials = String(latin.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap(\.first))
        } else {
            pinyin = ""
            initials = ""
        }
    }

    private static func isHan(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }

    private static func toPinyin(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        return (mutable as String).lowercased()
    }
}

struct CaptureHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let width: Int
    let height: Int
    let bytes: Int
    // nil means that indexing is pending. Empty text is a valid Vision result.
    var text: String?
    var recognitionFailed = false

    func matches(_ query: String) -> Bool {
        searchScore(for: query) != nil
    }

    /// Ranks multi-term, phrase, and offline Chinese pinyin matches in memory.
    /// Higher scores represent stronger matches; nil means no match.
    func searchScore(for query: String, index: CaptureHistorySearchIndex? = nil) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard let text, !text.isEmpty else { return nil }
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map { String($0).lowercased() }
        guard !terms.isEmpty else { return 0 }

        let idx = index ?? CaptureHistorySearchIndex(text: text)
        let compactQuery = terms.joined()
        if text.localizedStandardContains(trimmed) { return 300 }
        if idx.compact.contains(compactQuery) { return 260 }

        var directHits = 0
        var pinyinHits = 0
        for term in terms {
            if idx.normalized.contains(term) || idx.compact.contains(term) {
                directHits += 1
            } else if term.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                if !idx.pinyin.isEmpty && idx.pinyin.contains(term) {
                    pinyinHits += 2
                } else if term.count >= 2 && !idx.initials.isEmpty && idx.initials.contains(term) {
                    pinyinHits += 1
                } else {
                    return nil
                }
            } else {
                return nil
            }
        }
        return directHits == terms.count ? 200 : 100 + pinyinHits
    }
}

/// One private directory per result. The only OCR input is the final exported
/// PNG, so neither the original screen nor any underlying layers are indexed.
struct CaptureHistoryStore: Sendable {
    static let countLimit = 100
    static let byteLimit = 512 * 1024 * 1024
    let root: URL

    init(directory: URL) {
        root = directory.appendingPathComponent("CaptureHistory.noindex", isDirectory: true)
    }

    private func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func metadata(_ id: UUID) -> URL { folder(id).appendingPathComponent("entry.json") }

    private func write(_ entry: CaptureHistoryEntry) throws {
        try JSONEncoder().encode(entry).write(to: metadata(entry.id), options: .atomic)
    }

    func save(_ image: CGImage, at date: Date) throws {
        try Task.checkCancellation()
        let manager = FileManager.default
        var directory = root
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: permissions)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)

        let id = UUID(), item = folder(id)
        try manager.createDirectory(at: item, withIntermediateDirectories: false, attributes: permissions)
        do {
            let file = item.appendingPathComponent("image.png")
            try Self.encode(image, to: file)
            try Task.checkCancellation()
            let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard bytes <= Self.byteLimit else { throw CoreError.message("截图超过历史容量限制，未收录。") }
            let scale = min(1, 168 / CGFloat(max(image.width, image.height)))
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CoreError.message("无法为截图创建缩略图。")
            }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let thumbnail = c.makeImage() else { throw CoreError.message("无法渲染截图缩略图。") }
            try Self.encode(thumbnail, to: item.appendingPathComponent("thumbnail.png"))
            // Publish the metadata last. A partial write must never be listed.
            try Task.checkCancellation()
            try write(CaptureHistoryEntry(id: id, date: date, width: image.width, height: image.height, bytes: bytes))
        } catch {
            try? manager.removeItem(at: item)
            throw error
        }
    }

    private static func encode(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CoreError.message("无法创建历史图片文件。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CoreError.message("保存历史截图失败。") }
    }

    func pngData(_ id: UUID) throws -> Data {
        try Data(contentsOf: folder(id).appendingPathComponent("image.png"), options: .mappedIfSafe)
    }

    func image(_ id: UUID, thumbnail: Bool = false, preview: Bool = false) throws -> CGImage {
        let url = folder(id).appendingPathComponent(thumbnail ? "thumbnail.png" : "image.png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw CoreError.message("无法读取截图，文件可能已被删除。")
        }
        let image: CGImage?
        if preview {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image else { throw CoreError.message("无法解码历史截图。") }
        return image
    }

    func load(days: Int, now: Date = Date()) throws -> [CaptureHistoryEntry] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let urls = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey, .isSymbolicLinkKey])
        var entries: [CaptureHistoryEntry] = []
        for url in urls {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            guard let info = try? url.resourceValues(forKeys: [.creationDateKey, .isSymbolicLinkKey]),
                  info.isSymbolicLink != true else { continue }
            guard let data = try? Data(contentsOf: metadata(id)),
                  let entry = try? JSONDecoder().decode(CaptureHistoryEntry.self, from: data),
                  entry.id == id, (0...Self.byteLimit).contains(entry.bytes),
                  manager.fileExists(atPath: url.appendingPathComponent("image.png").path)
            else {
                // A second instance might still be writing a new capture.
                if let created = info.creationDate, created < cutoff { try? remove(id) }
                continue
            }
            entries.append(entry)
        }
        entries.sort { $0.date > $1.date }
        var kept: [CaptureHistoryEntry] = [], bytes = 0
        for entry in entries {
            bytes += entry.bytes
            if entry.date <= cutoff || kept.count >= Self.countLimit || bytes > Self.byteLimit {
                try remove(entry.id)
            } else {
                kept.append(entry)
            }
        }
        return kept
    }

    func update(_ entry: CaptureHistoryEntry) throws {
        // A deleted item cannot be recreated by a late OCR result.
        guard FileManager.default.fileExists(atPath: metadata(entry.id).path) else { return }
        try write(entry)
    }

    func remove(_ id: UUID) throws {
        let item = folder(id)
        if FileManager.default.fileExists(atPath: item.path) { try FileManager.default.removeItem(at: item) }
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    /// Tile long captures to keep Vision's working set bounded. Overlap protects
    /// characters and lines at seams. Only the searchable text is retained.
    func recognize(_ id: UUID) throws -> String {
        try Task.checkCancellation()
        let source = try image(id)
        let tile = 3072, overlap = 128
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        var lines: [String] = []
        for y in stride(from: 0, to: source.height, by: tile) {
            for x in stride(from: 0, to: source.width, by: tile) {
                try Task.checkCancellation()
                let core = CGRect(x: x, y: y, width: tile, height: tile)
                let rect = core.insetBy(dx: -CGFloat(overlap), dy: -CGFloat(overlap)).intersection(bounds)
                try autoreleasepool {
                    guard let crop = source.cropping(to: rect) else { throw CoreError.message("无法读取待识别的区域。") }
                    for line in try SystemOCR.recognizeBlocks(crop, mergeParagraphs: false) {
                        // Assign each overlap line to the tile containing its center.
                        let center = CGPoint(x: rect.minX + line.normalizedRect.midX * rect.width,
                                             y: rect.minY + line.normalizedRect.midY * rect.height)
                        if core.contains(center) { lines.append(line.text) }
                    }
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Serialize mutations in the order requested by the user. OCR runs separately,
/// one image at a time, so deleting or clearing never waits on Vision.
@MainActor final class CaptureHistory: ObservableObject {
    @Published private(set) var entries: [CaptureHistoryEntry] = []
    @Published private(set) var error: String?
    @Published private(set) var enabled = false
    @Published private(set) var days = 7
    private(set) var store: CaptureHistoryStore?
    private(set) var mutation: Task<Void, Never>?
    private var writes: [UUID: Task<Void, Never>] = [:]
    private var lastOperation: UUID?
    private var indexing: Task<Void, Never>?
    private var indexingID: UUID?
    private var expiry: Task<Void, Never>?
    private var generation = 0
    private var writeGeneration = 0
    private var searchIndexes: [UUID: (text: String, index: CaptureHistorySearchIndex)] = [:]

    func search(_ query: String) -> [CaptureHistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        var activeIDs = Set<UUID>()
        var scored: [(entry: CaptureHistoryEntry, score: Int)] = []
        for entry in entries {
            activeIDs.insert(entry.id)
            guard let text = entry.text, !text.isEmpty else { continue }
            let index: CaptureHistorySearchIndex
            if let cached = searchIndexes[entry.id], cached.text == text {
                index = cached.index
            } else {
                index = CaptureHistorySearchIndex(text: text)
                searchIndexes[entry.id] = (text, index)
            }
            if let score = entry.searchScore(for: trimmed, index: index) {
                scored.append((entry, score))
            }
        }
        if searchIndexes.count > activeIDs.count {
            searchIndexes = searchIndexes.filter { activeIDs.contains($0.key) }
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.date > rhs.entry.date
        }.map(\.entry)
    }

    deinit {
        indexing?.cancel()
        expiry?.cancel()
    }

    func configure(directory: URL?, enabled: Bool, days: Int) {
        self.enabled = enabled
        self.days = [1, 7, 30].contains(days) ? days : 7
        store = directory.map { CaptureHistoryStore(directory: $0) }
        invalidate()
        if !enabled { cancelWrites() }
        refresh()
    }

    func refresh() { perform { _ in } }

    func record(_ image: CGImage) {
        guard enabled else { return }
        let date = Date()
        perform(isWrite: true) { try $0.save(image, at: date) }
    }

    // Clearing or disabling history also invalidates screenshots still being exported.
    func recordAfterSave(_ image: CGImage) -> (@MainActor () -> Void)? {
        guard enabled else { return nil }
        let revision = writeGeneration
        return { [weak self] in
            guard let self, self.writeGeneration == revision else { return }
            self.record(image)
        }
    }

    func remove(_ id: UUID) {
        if indexingID == id { cancelIndexing() }
        entries.removeAll { $0.id == id }
        perform { try $0.remove(id) }
    }

    func clear() {
        invalidate()
        cancelWrites()
        entries.removeAll()
        perform { try $0.clear() }
    }

    func retry(_ entry: CaptureHistoryEntry) {
        var pending = entry
        pending.recognitionFailed = false
        update(pending)
    }

    private func invalidate() {
        generation += 1
        expiry?.cancel()
        cancelIndexing()
    }

    private func cancelIndexing() {
        indexing?.cancel()
        indexing = nil
        indexingID = nil
    }

    private func cancelWrites() {
        writeGeneration += 1
        for task in writes.values { task.cancel() }
        writes.removeAll()
    }

    private func update(_ entry: CaptureHistoryEntry) {
        guard enabled else { return }
        perform(isWrite: true) { try $0.update(entry) }
    }

    private func perform(isWrite: Bool = false, _ change: @escaping @Sendable (CaptureHistoryStore) throws -> Void) {
        guard let store else { error = "无法打开本机截图历史目录。"; return }
        let previous = mutation, operation = UUID(), days = self.days
        lastOperation = operation
        let task = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            let result = Result {
                try Task.checkCancellation()
                try change(store)
                return try store.load(days: days)
            }
            await self?.receive(result, operation: operation)
        }
        mutation = task
        if isWrite { writes[operation] = task }
    }

    private func receive(_ result: Result<[CaptureHistoryEntry], Error>, operation: UUID) {
        writes[operation] = nil
        guard operation == lastOperation else { return }
        mutation = nil
        do {
            entries = try result.get()
            error = nil
        } catch {
            self.error = error.localizedDescription
            return
        }
        expiry?.cancel()
        if let date = entries.last?.date {
            let delay = max(1, date.timeIntervalSinceNow + Double(days) * 86_400)
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.refresh()
            }
        }
        if let indexingID, entries.allSatisfy({ $0.id != indexingID }) { cancelIndexing() }
        guard enabled, indexing == nil, let entry = entries.first(where: { $0.text == nil && !$0.recognitionFailed }),
              let store else { return }
        let revision = generation
        indexingID = entry.id
        indexing = Task.detached(priority: .utility) { [weak self] in
            let text = try? store.recognize(entry.id)
            guard !Task.isCancelled else { return }
            await self?.indexed(entry, text: text, revision: revision)
        }
    }

    private func indexed(_ item: CaptureHistoryEntry, text: String?, revision: Int) {
        guard revision == generation, indexingID == item.id else { return }
        indexingID = nil
        indexing = nil
        var entry = item
        entry.text = text
        entry.recognitionFailed = text == nil
        update(entry)
    }

    /// Wait for pending work, including any index commit triggered by a save.
    func waitUntilIdle() async {
        while true {
            let pending = lastOperation
            await mutation?.value
            if let indexing { await indexing.value; continue }
            if pending == lastOperation { return }
        }
    }
}
