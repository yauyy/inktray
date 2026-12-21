import AppKit
import SwiftUI
import Translation
import InktrayCore

enum SystemTranslation {
    /// Installed languages can run without a window on macOS 26 and later.
    /// Earlier systems and the download consent sheet need a SwiftUI translation task.
    static func withSession(source: String, target: String,
                            work: @escaping @Sendable (TranslationSession) async throws -> [String]) async throws -> [String] {
        let from = Locale.Language(identifier: source)
        let to = Locale.Language(identifier: target)
        let status = await LanguageAvailability().status(from: from, to: to)
        try Task.checkCancellation()
        guard status != .unsupported else {
            throw CoreError.message("系统翻译不支持这组语言，请更换语言或切换到本地模型。")
        }
        do {
            if #available(macOS 26, *), status == .installed {
                return try await work(TranslationSession(installedSource: from, target: to))
            }
            return try await translateInWindow(from: from, to: to, work: work)
        } catch is CancellationError {
            throw CancellationError()
        } catch is TranslationError {
            try Task.checkCancellation()
            throw CoreError.message("系统翻译未完成，请在「系统设置 → 通用 → 语言与地区 → 翻译语言」检查语言包后重试。")
        }
    }

    @MainActor private static func translateInWindow(from: Locale.Language, to: Locale.Language,
                                                    work: @escaping @Sendable (TranslationSession) async throws -> [String]) async throws -> [String] {
        // Nonactivating capture panels are absent from orderedWindows.
        let window = (NSApp.keyWindow as? CaptureWindow) ?? NSApp.windows.first { $0.isVisible && $0 is TranslationWindow }
        guard let content = window?.contentView else {
            throw CoreError.message("请打开翻译窗口，按提示下载所需语言包后重试。")
        }
        // Keep the session inside the SwiftUI task. Removing the view cancels it
        // when the caller edits the source or dismisses a capture.
        let (stream, continuation) = AsyncThrowingStream<[String], Error>.makeStream()
        let anchor = NSHostingView(rootView: Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
            .translationTask(source: from, target: to) { session in
                do {
                    continuation.yield(try await work(session))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            })
        content.addSubview(anchor)
        defer { anchor.removeFromSuperview() }
        for try await result in stream { return result }
        throw CancellationError()
    }
}
