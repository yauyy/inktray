import AppKit

enum RecordingClipboard {
    static let stagePrefix = "inktray-clipboard-"
    static let retentionInterval: TimeInterval = 24 * 60 * 60

    /// Closing or deleting the preview must leave the file URL on the clipboard
    /// readable. A hard link makes this independent of the recording's lifetime.
    static func stage(_ source: URL, named filename: String,
                      in root: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let manager = FileManager.default
        let directory = root.appendingPathComponent("\(stagePrefix)\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent(filename)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            do { try manager.linkItem(at: source, to: file) }
            catch { try manager.copyItem(at: source, to: file) }
            return file
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    @MainActor static func publish(_ file: URL, to pasteboard: NSPasteboard = .general) throws {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([file as NSURL]) else {
            removeStage(file)
            throw RecordingFailure("无法写入剪贴板。")
        }
        guard pasteboard == .general else { return }
        let keepDirectory = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        Task.detached(priority: .utility) {
            pruneExpiredStages(keeping: keepDirectory)
        }
    }

    static func pruneExpiredStages(in root: URL = FileManager.default.temporaryDirectory,
                                   olderThan age: TimeInterval = retentionInterval,
                                   keeping protectedDirectory: URL? = nil,
                                   now: Date = Date()) {
        let manager = FileManager.default
        let cutoff = now.addingTimeInterval(-age)
        let kept = protectedDirectory?.resolvingSymlinksInPath().standardizedFileURL
        guard let entries = try? manager.contentsOfDirectory(at: root,
                                                             includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
                                                             options: [.skipsHiddenFiles]) else { return }
        for directory in entries where directory.lastPathComponent.hasPrefix(stagePrefix) {
            if let kept, directory.resolvingSymlinksInPath().standardizedFileURL == kept { continue }
            let values = try? directory.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let timestamp = values?.contentModificationDate ?? values?.creationDate
            if let timestamp, timestamp < cutoff {
                try? manager.removeItem(at: directory)
            }
        }
    }

    static func removeStage(_ file: URL, in root: URL = FileManager.default.temporaryDirectory) {
        let manager = FileManager.default
        let directory = file.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix(stagePrefix),
              directory.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == root.resolvingSymlinksInPath().standardizedFileURL else { return }
        try? manager.removeItem(at: directory)
    }
}
