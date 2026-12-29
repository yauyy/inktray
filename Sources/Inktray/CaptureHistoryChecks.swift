import AppKit
import SwiftUI
import InktrayCore

/// All files and OCR inputs are generated here. The real history and clipboard
/// are never accessed, even if the user has already enabled history.
@MainActor enum CaptureHistoryChecks {
    static func run(output: URL) async throws {
        let manager = FileManager.default
        let folder = output.appendingPathComponent("history-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let model = AppModel(storeDirectory: folder)
        let history = model.captureHistory
        let store = CaptureHistoryStore(directory: folder)
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        guard !legacy.captureHistoryEnabled, legacy.captureHistoryDays == 7, !history.enabled else {
            throw failure("新用户或升级后的截图历史意外开启。")
        }

        let long = try fixture()
        guard let short = long.cropping(to: CGRect(x: 0, y: 0, width: 800, height: 260)) else {
            throw failure("无法裁剪历史图片夹具。")
        }
        history.record(short)
        await history.waitUntilIdle()
        guard !manager.fileExists(atPath: store.root.path) else { throw failure("未启用时创建了历史目录。") }

        model.settings.captureHistoryEnabled = true
        model.settings.captureHistoryDays = 1
        model.saveSettings()
        let saved = try SettingsStore(directory: folder).load()
        guard saved.captureHistoryEnabled, saved.captureHistoryDays == 1 else { throw failure("历史设置未保存。") }
        history.record(long)
        let png = folder.appendingPathComponent("overwritten.png")
        model.saveImage(long, to: png, record: false)
        model.saveImage(short, to: png, record: true)
        model.settings.captureHistoryDays = 7
        guard await ImageExport.pendingSave?.value == true, ImageExport.pendingSave == nil,
              model.status == "已保存：overwritten.png",
              let final = NSBitmapImageRep(data: try Data(contentsOf: png))?.cgImage else {
            throw failure("连续保存图片未正确完成。")
        }
        try ScrollCaptureChecks.identical(final, short, "同名文件没有保留最后一次保存的内容")
        model.settings.captureHistoryDays = 1
        model.saveImage(short, to: folder.appendingPathComponent("missing/failure.png"), record: true)
        guard await ImageExport.pendingSave?.value == false, model.error != nil else {
            throw failure("写入失败未反馈错误。")
        }
        model.error = nil
        await history.waitUntilIdle()
        let entries = history.entries
        guard history.error == nil, entries.count == 2, let latest = entries.first, latest.height == short.height,
              latest.matches("  4827 "), !latest.matches("90764"), !latest.matches("9643"),
              entries[1].matches("4827"), entries[1].matches("9643"), !entries[1].matches("90764"),
              entries[1].matches("4827 9643"), !latest.matches("4827 9643"),
              history.search("4827 9643").map(\.id) == [entries[1].id] else {
            throw failure("本机文字识别、遮挡隔离、长图分片或多词搜索失败。\(history.error ?? "")")
        }
        let pinyinSample = CaptureHistoryEntry(id: UUID(), date: Date(), width: 100, height: 100, bytes: 10, text: "订单发票 2026")
        guard pinyinSample.matches("dingdan 2026"), pinyinSample.matches("ddfp"), !pinyinSample.matches("fapiao 9999") else {
            throw failure("中文拼音或首字母搜索失败。")
        }
        let reopened = try store.load(days: 1)
        let actual = try store.image(latest.id)
        let storedPNG = try store.pngData(latest.id)
        guard let copied = NSBitmapImageRep(data: storedPNG)?.cgImage else { throw failure("无法读取历史 PNG") }
        try ScrollCaptureChecks.identical(copied, actual, "历史复制与原图像素不一致")
        let thumbnail = try store.image(latest.id, thumbnail: true)
        guard reopened == entries, actual.width == short.width, actual.height == short.height,
              thumbnail.width <= 168, thumbnail.height <= 168 else { throw failure("重开后截图、缩略图或文字索引异常。") }

        try await preview(model, output: output)
        history.remove(latest.id)
        await history.waitUntilIdle()
        guard history.entries == [entries[1]], (try? store.image(latest.id)) == nil else {
            throw failure("删除单条历史时残留图片或误删了其他条目。")
        }
        try store.save(short, at: Date().addingTimeInterval(-2 * 86_400))
        history.refresh()
        await history.waitUntilIdle()
        guard history.entries == [entries[1]], try store.load(days: 30) == history.entries else {
            throw failure("过期截图和索引未清理。")
        }

        model.settings.captureHistoryEnabled = false
        history.record(short)
        await history.waitUntilIdle()
        guard history.entries == [entries[1]] else { throw failure("停用后历史仍在新增或丢失。") }
        model.settings.captureHistoryEnabled = true
        history.record(long)
        let jpg = folder.appendingPathComponent("cleared.jpg")
        model.saveImage(short, to: jpg, record: true)
        model.status = "正在识别截图…"
        history.clear()
        guard await ImageExport.pendingSave?.value == true,
              model.status == "正在识别截图…",
              try Data(contentsOf: jpg).starts(with: [0xff, 0xd8]) else {
            throw failure("清空历史中断了用户要求保存的 JPEG。")
        }
        await history.waitUntilIdle()
        guard history.entries.isEmpty, history.error == nil, !manager.fileExists(atPath: store.root.path) else {
            throw failure("清空后仍有图片、索引或迟到写入。")
        }
        try await preview(model, output: output, prefix: "capture-history-empty")

        let report = ["defaultOff": true, "settingsPersistence": true, "disabledNoWrites": true,
                      "localVisionSearch": true, "finalPixelsOnly": true, "longCaptureSearch": true,
                      "reopen": true, "remove": true, "expiry": true, "clearDuringSave": true,
                      "orderedImageSaves": true, "saveFailure": true, "clearDuringExport": true]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("capture-history.json"))
    }

    private static func preview(_ model: AppModel, output: URL, prefix: String = "capture-history") async throws {
        for (name, appearance, size) in [
            ("light", NSAppearance.Name.aqua, CGSize(width: 820, height: 520)),
            ("dark", NSAppearance.Name.darkAqua, CGSize(width: 660, height: 440))
        ] {
            let rect = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            CaptureHistoryView.install(in: window, model: model)
            window.setContentSize(size)
            guard let host = window.contentView else { throw failure("无法获取历史窗口内容视图。") }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("无法生成历史窗口预览。") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("历史窗口预览编码失败。") }
            try data.write(to: output.appendingPathComponent("\(prefix)-\(name).png"))
        }
        await model.captureHistory.waitUntilIdle()
    }

    private static func fixture() throws -> CGImage {
        let size = CGSize(width: 800, height: 3600)
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("无法创建历史图片夹具。")
        }
        c.setFillColor(NSColor.white.cgColor)
        c.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        for (line, y) in [("INVOICE 4827", 3500), ("PRIVATE 90764", 3380), ("RECEIPT 9643", 160)] {
            (line as NSString).draw(at: CGPoint(x: 50, y: y),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 54, weight: .semibold),
                                                     .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        c.setFillColor(NSColor.black.cgColor)
        c.fill(CGRect(x: 40, y: 3360, width: 500, height: 90))
        guard let image = c.makeImage() else { throw failure("无法生成历史图片夹具。") }
        return image
    }

    private static func failure(_ message: String) -> Error { CoreError.message(message) }
}
