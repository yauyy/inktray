import AppKit

enum RecordingClipboard {
    @MainActor private static var lastPublishedFile: URL?

    /// Closing or deleting the preview must leave the file URL on the clipboard
    /// readable. A hard link makes this independent of the recording's lifetime.
    static func stage(_ source: URL, named filename: String) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("inktray-clipboard-\(UUID().uuidString)", isDirectory: true)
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
        let replaced = lastPublishedFile
        lastPublishedFile = file
        if let replaced, replaced != file {
            // Give a destination app time to finish any paste it already began.
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(90))
                removeStage(replaced)
            }
        }
    }

    static func removeStage(_ file: URL) {
        let manager = FileManager.default
        let directory = file.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix("inktray-clipboard-"),
              directory.deletingLastPathComponent().standardizedFileURL == manager.temporaryDirectory.standardizedFileURL else { return }
        try? manager.removeItem(at: directory)
    }
}
