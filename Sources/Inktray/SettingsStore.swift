import Foundation
import Security
import CSQLite

enum EngineMode: String, Codable, CaseIterable, Identifiable {
    case systemOCR, systemTranslation, localService
    // Keep older engine settings decodable while the remote mode is disabled.
    case remoteAPI
    static let remoteUnavailableMessage = "远端 API 服务已停用，请在设置中切换到可用引擎。"
    var id: String { rawValue }
    var title: String {
        switch self { case .systemOCR: "系统 OCR（离线）"; case .systemTranslation: "系统翻译"; case .localService: "本地模型服务"; case .remoteAPI: "远端 API" }
    }
}

struct EngineConfig: Codable, Equatable {
    var mode: EngineMode = .localService
    var baseURL = "http://127.0.0.1:1234/v1"
    var model = ""
    var instruction = ""
    static let ocr = EngineConfig(mode: .systemOCR)
    static let translation = EngineConfig(mode: .systemTranslation)
}

enum PinHighlightStyle: String, Codable, CaseIterable, Identifiable {
    case none, outline, glow
    var id: String { rawValue }
    var title: String { switch self { case .none: "无"; case .outline: "描边"; case .glow: "柔光" } }
}

struct PinAppearance: Codable, Equatable {
    var borderEnabled = false
    var borderColor = "#B7BDC8"
    var borderWidth: Double = 1
    var shadowEnabled = true
    var highlightStyle = PinHighlightStyle.outline
    var highlightColor = "#1684FF"
    var highlightWidth: Double = 1
    private var highlightDefaultsVersion: Int? = 2

    var normalized: PinAppearance {
        var value = self
        // Older preferences had no version and used a blue, two-point glow.
        if (highlightDefaultsVersion ?? 1) < 2 {
            let defaults = PinAppearance()
            if highlightStyle == .glow, highlightWidth == 2,
               highlightColor.caseInsensitiveCompare(defaults.highlightColor) == .orderedSame {
                value.highlightStyle = defaults.highlightStyle
                value.highlightWidth = defaults.highlightWidth
            }
            value.highlightDefaultsVersion = 2
        }
        value.borderWidth = borderWidth.isFinite ? min(6, max(1, borderWidth)) : 1
        value.highlightWidth = value.highlightWidth.isFinite ? min(6, max(1, value.highlightWidth)) : 1
        return value
    }
}

struct UserSettings: Codable {
    var ocr = EngineConfig.ocr
    var translation = EngineConfig.translation
    var speech = TranslationSpeechSettings()
    var localOnly = true
    var appearance = "system"
    var captureToolbarSkin: CaptureSkin = .system
    var smartPrivacyEnabled = false
    var captureHistoryEnabled = false
    var captureHistoryDays = 7
    var captureCursor = false
    var captureInfo = true
    var captureMagnifier = true
    var captureWindowDetection = true
    var captureMainToolbar = true
    var captureSideToolbar = true
    var captureToolbar = CaptureToolbarConfiguration()
    /// Selection border and resize-handle color, as #RRGGBB.
    var captureSelectionColor = "#2F80E7"
    /// Annotation sizes in points. Each stroke tool keeps its own width;
    /// `annotationLineWidth` (the original key) is the shape width.
    var annotationLineWidth: CGFloat = 5
    var annotationPenLineWidth: CGFloat = 5
    var annotationArrowLineWidth: CGFloat = 5
    var annotationBrushSize: CGFloat = 28
    var annotationNumberDiameter: CGFloat = 30
    var annotationDefaults: AnnotationDefaults {
        get { AnnotationDefaults(shapeLineWidth: annotationLineWidth, penLineWidth: annotationPenLineWidth, arrowLineWidth: annotationArrowLineWidth,
                                 brushSize: annotationBrushSize, numberDiameter: annotationNumberDiameter) }
        set {
            let v = newValue.clamped
            annotationLineWidth = v.shapeLineWidth; annotationPenLineWidth = v.penLineWidth; annotationArrowLineWidth = v.arrowLineWidth
            annotationBrushSize = v.brushSize; annotationNumberDiameter = v.numberDiameter
        }
    }
    var copyClosesCapture = true
    var imageFormat = "png"
    var colorValueFormat = ColorValueFormat.hex
    var scrollCaptureAxis = ScrollCaptureAxis.vertical
    var scrollCaptureAutomaticCrop = false
    var pinAppearance = PinAppearance()
    var confirmBeforeClosingPins = true
    var confirmBeforeDiscardingRecording = true
    var shortcuts = ShortcutBinding.defaults
    private var shortcutDefaultsVersion = 1
    init() {}
    enum CodingKeys: String, CodingKey { case ocr, translation, speech, localOnly, appearance, smartPrivacyEnabled, captureHistoryEnabled, captureHistoryDays, captureToolbarSkin, captureCursor, captureInfo, captureMagnifier, captureWindowDetection, captureMainToolbar, captureSideToolbar, captureToolbar, captureSelectionColor, annotationLineWidth, annotationPenLineWidth, annotationArrowLineWidth, annotationBrushSize, annotationNumberDiameter, copyClosesCapture, imageFormat, colorValueFormat, scrollCaptureAxis, scrollCaptureAutomaticCrop, shortcuts, shortcutDefaultsVersion, pinAppearance, confirmBeforeClosingPins, confirmBeforeDiscardingRecording }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ocr = (try? c.decodeIfPresent(EngineConfig.self, forKey: .ocr)) ?? .ocr
        translation = (try? c.decodeIfPresent(EngineConfig.self, forKey: .translation)) ?? .translation
        // Earlier versions saved an empty local service even when no engine was configured.
        if translation.mode == .localService, translation.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            translation.mode = .systemTranslation
        }
        speech = ((try? c.decode(TranslationSpeechSettings.self, forKey: .speech)) ?? TranslationSpeechSettings()).normalized
        localOnly = (try? c.decodeIfPresent(Bool.self, forKey: .localOnly)) ?? true
        appearance = (try? c.decodeIfPresent(String.self, forKey: .appearance)) ?? "system"
        captureToolbarSkin = (try? c.decode(CaptureSkin.self, forKey: .captureToolbarSkin)) ?? .system
        smartPrivacyEnabled = (try? c.decode(Bool.self, forKey: .smartPrivacyEnabled)) ?? false
        captureHistoryEnabled = (try? c.decode(Bool.self, forKey: .captureHistoryEnabled)) ?? false
        if let days = try? c.decode(Int.self, forKey: .captureHistoryDays), [1, 7, 30].contains(days) {
            captureHistoryDays = days
        }
        captureCursor = (try? c.decodeIfPresent(Bool.self, forKey: .captureCursor)) ?? false
        captureInfo = (try? c.decodeIfPresent(Bool.self, forKey: .captureInfo)) ?? true
        captureMagnifier = (try? c.decodeIfPresent(Bool.self, forKey: .captureMagnifier)) ?? true
        captureWindowDetection = (try? c.decodeIfPresent(Bool.self, forKey: .captureWindowDetection)) ?? true
        captureMainToolbar = (try? c.decodeIfPresent(Bool.self, forKey: .captureMainToolbar)) ?? true
        captureSideToolbar = (try? c.decodeIfPresent(Bool.self, forKey: .captureSideToolbar)) ?? true
        captureToolbar = ((try? c.decodeIfPresent(CaptureToolbarConfiguration.self, forKey: .captureToolbar)) ?? CaptureToolbarConfiguration()).normalized
        captureSelectionColor = (try? c.decodeIfPresent(String.self, forKey: .captureSelectionColor)) ?? "#2F80E7"
        // Settings saved before per-tool widths had one shared width: every tool starts from it.
        let sharedWidth = (try? c.decodeIfPresent(CGFloat.self, forKey: .annotationLineWidth)) ?? 5
        annotationDefaults = AnnotationDefaults(shapeLineWidth: sharedWidth,
                                                penLineWidth: (try? c.decodeIfPresent(CGFloat.self, forKey: .annotationPenLineWidth)) ?? sharedWidth,
                                                arrowLineWidth: (try? c.decodeIfPresent(CGFloat.self, forKey: .annotationArrowLineWidth)) ?? sharedWidth,
                                                brushSize: (try? c.decodeIfPresent(CGFloat.self, forKey: .annotationBrushSize)) ?? 28,
                                                numberDiameter: (try? c.decodeIfPresent(CGFloat.self, forKey: .annotationNumberDiameter)) ?? 30)
        copyClosesCapture = (try? c.decodeIfPresent(Bool.self, forKey: .copyClosesCapture)) ?? true
        imageFormat = (try? c.decodeIfPresent(String.self, forKey: .imageFormat)) ?? "png"
        colorValueFormat = (try? c.decode(ColorValueFormat.self, forKey: .colorValueFormat)) ?? .hex
        scrollCaptureAxis = (try? c.decodeIfPresent(ScrollCaptureAxis.self, forKey: .scrollCaptureAxis)) ?? .vertical
        scrollCaptureAutomaticCrop = (try? c.decodeIfPresent(Bool.self, forKey: .scrollCaptureAutomaticCrop)) ?? false
        shortcuts = (try? c.decodeIfPresent([String: ShortcutBinding].self, forKey: .shortcuts)) ?? ShortcutBinding.defaults
        // A missing key in newer settings means the user explicitly cleared it.
        let clear = ShortcutBinding.recordingClear
        if !c.contains(.shortcutDefaultsVersion), shortcuts[ShortcutAction.clearRecordingAnnotations.rawValue] == nil,
           !shortcuts.values.contains(where: { $0.keyCode == clear.keyCode && $0.modifiers == clear.modifiers }) {
            shortcuts[ShortcutAction.clearRecordingAnnotations.rawValue] = clear
        }
        pinAppearance = ((try? c.decodeIfPresent(PinAppearance.self, forKey: .pinAppearance)) ?? PinAppearance()).normalized
        confirmBeforeClosingPins = (try? c.decodeIfPresent(Bool.self, forKey: .confirmBeforeClosingPins)) ?? true
        confirmBeforeDiscardingRecording = (try? c.decodeIfPresent(Bool.self, forKey: .confirmBeforeDiscardingRecording)) ?? true
    }
}

final class SettingsStore {
    private var db: OpaquePointer?
    let directory: URL
    init(directory: URL? = nil) throws {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Inktray", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        guard sqlite3_open(self.directory.appendingPathComponent("inktray.sqlite3").path, &db) == SQLITE_OK else { throw StoreError.database }
        sqlite3_busy_timeout(db, 2000)
        var versionStatement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &versionStatement, nil) == SQLITE_OK, sqlite3_step(versionStatement) == SQLITE_ROW else { throw StoreError.database }
        let version = sqlite3_column_int(versionStatement, 0); sqlite3_finalize(versionStatement)
        guard version <= 1 else { throw StoreError.newerDatabase }
        guard sqlite3_exec(db, "PRAGMA foreign_keys=ON; BEGIN; CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value_json TEXT NOT NULL, updated_at INTEGER NOT NULL); PRAGMA user_version=1; COMMIT;", nil, nil, nil) == SQLITE_OK else { throw StoreError.database }
    }
    deinit { sqlite3_close(db) }
    func load() throws -> UserSettings {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value_json FROM settings WHERE key='user-settings'", -1, &statement, nil) == SQLITE_OK else { throw StoreError.database }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return UserSettings() }
        guard result == SQLITE_ROW, let pointer = sqlite3_column_text(statement, 0) else { throw StoreError.database }
        return try JSONDecoder().decode(UserSettings.self, from: Data(String(cString: pointer).utf8))
    }
    func save(_ settings: UserSettings) throws {
        let json = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO settings(key,value_json,updated_at) VALUES('user-settings',?,?) ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json,updated_at=excluded.updated_at", -1, &statement, nil) == SQLITE_OK else { throw StoreError.database }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, json, -1, transient)
        sqlite3_bind_int64(statement, 2, Int64(Date().timeIntervalSince1970 * 1000))
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.database }
    }
}

enum StoreError: LocalizedError {
    case database, newerDatabase, keychain(OSStatus)
    var errorDescription: String? {
        switch self { case .database: "本地设置库读写失败，请检查应用数据目录权限。"; case .newerDatabase: "此数据由更新版本创建，请使用新版应用，避免覆盖已有设置。"; case .keychain(let status): "系统钥匙串操作失败（\(status)）。" }
    }
}

enum Credentials {
    static func read(_ account: String) throws -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.inktray.desktop", kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data else { throw StoreError.keychain(status) }
        return String(decoding: data, as: UTF8.self)
    }
    static func write(_ value: String, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.inktray.desktop", kSecAttrAccount as String: account]
        if value.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw StoreError.keychain(result) }
            return
        }
        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }
}
