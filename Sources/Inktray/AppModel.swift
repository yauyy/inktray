import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import CoreImage
import InktrayCore

enum WorkspacePage: String, CaseIterable, Identifiable {
    case home = "工作台", image = "图片编辑", translation = "文字翻译", settings = "引擎设置"
    var id: String { rawValue }
    var symbol: String { switch self { case .home: "square.grid.2x2"; case .image: "crop.rotate"; case .translation: "character.bubble"; case .settings: "slider.horizontal.3" } }
}

enum ScreenshotOCRDestination {
    case clipboard
    case translation
}

@MainActor final class AppModel: ObservableObject {
    let updates = AppUpdateModel()
    @Published var page = WorkspacePage.translation { didSet { if oldValue != page { speech.stop(); onNavigate?() } } }
    @Published var settingsSection = SettingsSection.general
    @Published var translationDomain = "通用领域"
    @Published var translationPinned = false { didSet { onPinChanged?(translationPinned) } }
    @Published var showSourceImage = false
    @Published var shortcutMessage = ""
    @Published var shortcutFailure = false
    @Published var document: ImageDocument?
    @Published var settings = UserSettings() { didSet {
        preparedCapture = nil
        if settings.captureHistoryEnabled != oldValue.captureHistoryEnabled || settings.captureHistoryDays != oldValue.captureHistoryDays {
            configureCaptureHistory()
        }
        if status == "设置已保存", settings.translation != oldValue.translation || settings.ocr != oldValue.ocr { status = "就绪" }
        if settings.translation.mode != oldValue.translation.mode, taskKind == "translation" { task?.cancel() }
        modelConnectionSettingsChanged(from: oldValue)
        if settings.captureToolbarSkin != oldValue.captureToolbarSkin {
            let skin = settings.captureToolbarSkin
            coordinator?.updateToolbarSkin(skin)
            scrollSession?.updateToolbarSkin(skin)
            recordingController?.updateToolbarSkin(skin)
            for recording in pinnedRecordings { recording.updateToolbarSkin(skin) }
        }
        if settings.captureSelectionColor != oldValue.captureSelectionColor {
            recordingController?.selectionColor = settings.captureSelectionColor
        }
        if oldValue.pinAppearance != settings.pinAppearance {
            recordingController?.updatePinAppearance(settings.pinAppearance)
            for recording in pinnedRecordings { recording.updatePinAppearance(settings.pinAppearance) }
        }
        if oldValue.speech.normalized != settings.speech.normalized {
            if speech.activeTarget != nil { speech.stop() }
            if speech.error != nil { speech.clearError() }
        }
    } }
    @Published var sourceText = "" { didSet {
        if oldValue != sourceText, speech.activeTarget == .source { speech.stop() }
        inputRevision += 1; translatedText = ""; if taskKind == "translation" { task?.cancel() }
    } }
    @Published var translatedText = "" { didSet { if oldValue != translatedText, speech.activeTarget == .translation { speech.stop() } } }
    @Published private(set) var translationHistory: [TranslationHistoryEntry] = []
    @Published private(set) var translationHistoryError: String?
    @Published var sourceLanguage = "auto" { didSet {
        guard oldValue != sourceLanguage else { return }
        if speech.activeTarget == .source { speech.stop() }
        translationInputsChanged()
    } }
    @Published var targetLanguage = "auto" { didSet {
        guard oldValue != targetLanguage else { return }
        if speech.activeTarget == .translation { speech.stop() }
        translationInputsChanged()
    } }
    private var saveFeedbackID: UUID?
    @Published var status = "就绪" { didSet { saveFeedbackID = nil } }
    @Published var error: String? { didSet { saveFeedbackID = nil; screenCapturePermissionIssue = false } }
    @Published private(set) var screenCapturePermissionIssue = false
    @Published var isBusy = false
    @Published var isCapturing = false
    @Published private(set) var mediaActive = false
    @Published var hotkeyStatus = ""
    @Published var modelLists: [String: [String]] = [:]
    @Published var probeStatus: [String: String] = [:]
    @Published private(set) var modelLoading: Set<String> = []
    let speech: TranslationSpeechController
    private(set) var store: SettingsStore?
    private let client: EngineClient
    private let modelCredential: (String) throws -> String
    private let textPasteboard: NSPasteboard
    private let screenColorPicker: ScreenColorPicker
    private struct ModelConnection: Hashable {
        let mode: String
        let endpoint: String
        let localOnly: Bool
        init(_ config: EngineConfig, localOnly: Bool) {
            mode = config.mode.rawValue
            endpoint = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            self.localOnly = localOnly
        }
    }
    private var modelTasks: [String: Task<Void, Never>] = [:]
    private var modelRequests: [String: UUID] = [:]
    private var modelCache: [ModelConnection: [String]] = [:]
    private var task: Task<Void, Never>?
    private var imageCopyTask: Task<Void, Never>?
    private var taskKind = ""
    private var inputRevision = 0
    private var coordinator: CaptureCoordinator?
    private var preparedCapture: CaptureCoordinator?
    private var scrollSession: ScrollCaptureSession?
    private var previousFrontmostApp: NSRunningApplication?
    private(set) var recordingController: RecordingController?
    private var pinnedRecordings: [RecordingController] = []
    var pinImage: ((CGImage, CGRect) -> PinnedImageController?)?
    var onNavigate: (() -> Void)?
    var onPinChanged: ((Bool) -> Void)?
    let shortcuts = GlobalShortcuts()
    var onSettingsChanged: (() -> Void)?
    let captureHistory = CaptureHistory()
    var showCaptureHistory: (() -> Void)?
    var showWindow: (() -> Void)?
    var showSettingsWindow: ((NSScreen?) -> Void)?
    var onScreenCaptureRestartRequested: (() -> Void)?
    var setScreenCapturePermissionGuideVisible: ((Bool) -> Void)?
    var onCaptureFailure: ((String, Bool) -> Void)?
    var onTransientFeedback: ((String?) -> Void)?

    init(storeDirectory: URL? = nil, client: EngineClient = EngineClient(), modelCredential: @escaping (String) throws -> String = Credentials.read,
         speech: TranslationSpeechController? = nil, textPasteboard: NSPasteboard = .general,
         screenColorPicker: ScreenColorPicker? = nil) {
        self.client = client
        self.modelCredential = modelCredential
        self.speech = speech ?? TranslationSpeechController()
        self.textPasteboard = textPasteboard
        self.screenColorPicker = screenColorPicker ?? ScreenColorPicker()
        do { let store = try SettingsStore(directory: storeDirectory); settings = try store.load(); self.store = store }
        catch { self.error = error.localizedDescription }
        configureCaptureHistory()
    }
    private func configureCaptureHistory() {
        captureHistory.configure(directory: store?.directory, enabled: settings.captureHistoryEnabled, days: settings.captureHistoryDays)
    }
    func preloadCapture() {
        guard !isCapturing, !mediaActive, preparedCapture == nil else { return }
        let session = CaptureCoordinator(settings: settings)
        session.preloadToolbar()
        preparedCapture = session
    }
    func captureRegion(intent: CaptureAction = .edit, selectDisplay: Bool = false, ocrDestination: ScreenshotOCRDestination = .clipboard,
                       preserving menu: GlobalShortcuts.MenuTracking? = nil) {
        guard !screenColorPicker.isSampling else { return }
        if focusMediaCapture() { return }
        if let coordinator { coordinator.focus(); return }
        guard !isBusy, !isCapturing else { error = "请先完成或取消当前任务。"; return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousFrontmostApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        isCapturing = true
        // A stale preflight must not block ScreenCaptureKit or trigger a request
        // on every shortcut press. The process makes this request at most once.
        ScreenCapturePermission.shared.requestOnceIfNeeded()
        if screenCapturePermissionIssue { error = nil }
        let display = selectDisplay ? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }).map { ScreenCaptureService.screenID($0) } : nil
        let capture = prepareCaptureSession(intent: intent, display: display, ocrDestination: ocrDestination)
        do { try capture.prepare(preserving: menu, prefetch: true) }
        catch { captureFailed(error, session:capture); return }
        // Keep existing application windows on the desktop. The capture layer
        // covers them temporarily and excludes only its own input surface.
        Task { do {
                guard self.coordinator === capture else { return }
                try await capture.start()
            } catch { self.captureFailed(error, session:capture) }
        }
    }
    /// Shared session wiring also supports controlled lifecycle checks without TCC or desktop capture.
    func prepareCaptureSession(intent: CaptureAction = .edit, display: CGDirectDisplayID? = nil,
                               ocrDestination: ScreenshotOCRDestination = .clipboard) -> CaptureCoordinator {
        setScreenCapturePermissionGuideVisible?(false)
        onTransientFeedback?(nil)
        isCapturing = true
        let prepared = intent == .edit && display == nil ? preparedCapture : nil
        preparedCapture = nil
        let capture = prepared ?? CaptureCoordinator(settings: settings, primaryAction: intent, initialDisplayID: display)
        coordinator = capture
        capture.onAnnotationDefaultsChange = { [weak self] defaults in self?.rememberAnnotationDefaults(defaults) }
        capture.onCopiedImage = { [weak self] in self?.captureHistory.record($0) }
        capture.onCopySampledColor = { [weak self] color in self?.copyText(color) ?? false }
        capture.onCopySelectedText = { [weak self] text in self?.copyText(text) ?? false }
        capture.onCopyTranslation = { [weak self] in self?.copyText($0) ?? false }
        capture.onTranslateInPlace = { [weak self, weak capture] image in
            guard let self else { throw CancellationError() }
            return try await self.translateImageInPlace(image) { [weak capture] partial in
                capture?.showTranslationProgress(partial)
            }
        }
        capture.onRetranslate = { [weak self, weak capture] overlay, indices in
            guard let self else { throw CancellationError() }
            guard self.translationReady else { throw CoreError.message("请先连接翻译引擎并选择模型。") }
            return try await self.translateParagraphs(overlay, indices: indices, config: self.settings.translation,
                                                      credential: try self.translationCredential(self.settings.translation),
                                                      localOnly: self.settings.localOnly) { [weak capture] partial in
                capture?.showTranslationProgress(partial)
            }
        }
        capture.onTranslationDisplayed = { [weak self] overlay in
            self?.recordTranslation(sourceText: overlay.sourceText, translatedText: overlay.translatedText,
                                    source: overlay.sourceLanguage, target: overlay.targetLanguage)
        }
        capture.onOpenTranslationInWindow = { [weak self, weak capture] doc, source, translated in
            guard let self, let capture, self.coordinator === capture else { return }
            self.coordinator = nil; self.isCapturing = false; self.previousFrontmostApp = nil; self.flushAnnotationDefaults()
            self.setDocument(doc, navigate: false)
            self.sourceText = source
            self.translatedText = translated
            self.showSourceImage = true
            self.page = .translation
            self.status = "已从截图导入译文"
            self.showWindow?()
        }
        capture.onCancel = { [weak self, weak capture] in
            guard let self, let capture, self.coordinator === capture else { return }
            self.coordinator = nil; self.isCapturing = false; self.previousFrontmostApp = nil; self.flushAnnotationDefaults()
        }
        capture.onFinish = { [weak self, weak capture] image, action, frame in
            guard let self, let capture, self.coordinator === capture else { return }
            self.coordinator = nil; self.isCapturing = false; self.flushAnnotationDefaults()
            if action == .copy { self.copyImage(image) }
            else if action == .pin, let snapshot = image.flattened(), self.pinImage?(snapshot, frame) != nil {
                self.captureHistory.record(snapshot)
            }
            else if action == .save { self.saveImage(image) }
            else if action == .ocr { self.recognizeScreenshot(image, destination: ocrDestination) }
            else if action == .translate {
                self.setDocument(image, navigate: false)
                self.page = .translation; self.showSourceImage = true; self.showWindow?(); self.recognize(thenTranslate: true)
            }
            else if action == .edit { self.setDocument(image, navigate: false); self.page = .image; self.showWindow?() }
            else if action == .scrollCapture || action == .recording { self.beginMediaCapture(image: image, action: action, frame: frame) }
        }
        return capture
    }

    @discardableResult func focusMediaCapture() -> Bool {
        if let scrollSession { scrollSession.focus(); return true }
        if let recordingController { recordingController.focus(); return true }
        return false
    }

    private func beginMediaCapture(image: ImageDocument, action: CaptureAction, frame: CGRect) {
        let targetApp = previousFrontmostApp
        previousFrontmostApp = nil
        do {
            let region = try CaptureMediaRegion(globalFrame: frame)
            speech.stop()
            mediaActive = true
            if action == .scrollCapture {
                let session = ScrollCaptureSession(
                    region: region,
                    document: image,
                    defaultAxis: settings.scrollCaptureAxis,
                    toolbarSkin: settings.captureToolbarSkin,
                    targetApplication: targetApp,
                    captureRegion: { currentRegion in try await ScreenCaptureService.capture(region: currentRegion) }
                )
                let document = session.annotationDocument
                document.applyAnnotationDefaults(settings.annotationDefaults)
                document.onAnnotationDefaultsChange = { [weak self, weak document] in
                    if let document { self?.rememberAnnotationDefaults(document.annotationDefaults) }
                }
                session.onPickColor = { [weak self] color in
                    guard let self, let value = self.settings.colorValueFormat.string(for: color) else { return false }
                    return self.copyText(value)
                }
                scrollSession = session
                session.onCancel = { [weak self, weak session] in
                    guard let self, let session, self.scrollSession === session else { return }
                    self.flushAnnotationDefaults()
                    self.scrollSession = nil; self.mediaActive = self.recordingController != nil
                }
                session.onFinish = { [weak self, weak session] result in
                    guard let self, let session, self.scrollSession === session else { return }
                    self.flushAnnotationDefaults()
                    self.scrollSession = nil; self.mediaActive = self.recordingController != nil
                    let finalRegion = session.region
                    switch session.completionAction {
                    case .preview, .pin: self.presentLongCaptureResult(result, region: finalRegion)
                    case .copy:
                        self.status = "图片已复制"
                        self.captureHistory.record(result)
                    case .save: self.presentLongCaptureResult(result, region: finalRegion)?.saveImage()
                    }
                }
                session.show(); session.start()
            } else {
                if let targetApp, !targetApp.isTerminated,
                   targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    if #available(macOS 14.0, *) { NSApp.yieldActivation(to: targetApp) }
                    targetApp.activate()
                }
                image.applyAnnotationDefaults(settings.annotationDefaults)
                image.onAnnotationDefaultsChange = { [weak self, weak image] in
                    if let image { self?.rememberAnnotationDefaults(image.annotationDefaults) }
                }
                let controller = RecordingController(region: region, annotationDocument: image, pinAppearance: settings.pinAppearance,
                                                     toolbarSkin: settings.captureToolbarSkin)
                controller.shouldConfirmClose = { [weak self] in self?.settings.confirmBeforeClosingPins ?? true }
                controller.disableCloseConfirmation = { [weak self] in self?.disablePinCloseConfirmation() }
                controller.shouldConfirmDiscard = { [weak self] in self?.settings.confirmBeforeDiscardingRecording ?? true }
                controller.disableDiscardConfirmation = { [weak self] in self?.disableRecordingDiscardConfirmation() }
                controller.selectionColor = settings.captureSelectionColor
                controller.shortcuts = shortcuts
                recordingController = controller
                controller.onClose = { [weak self, weak controller] in
                    guard let self, let controller else { return }
                    if self.recordingController === controller {
                        self.recordingController = nil; self.mediaActive = self.scrollSession != nil
                        self.flushAnnotationDefaults()
                    }
                    self.pinnedRecordings.removeAll { $0 === controller }
                }
                controller.onPin = { [weak self, weak controller] in
                    guard let self, let controller, self.recordingController === controller else { return }
                    self.pinnedRecordings.append(controller)
                    self.recordingController = nil; self.mediaActive = self.scrollSession != nil
                    self.flushAnnotationDefaults()
                }
                controller.onReselect = { [weak self] in self?.captureRegion(intent: .recording) }
                controller.show()
            }
        } catch {
            mediaActive = false; self.error = error.localizedDescription
            onCaptureFailure?(error.localizedDescription, false)
        }
    }

    @discardableResult func presentLongCaptureResult(_ image: CGImage, region: CaptureMediaRegion) -> PinnedImageController? {
        let frame = region.resultFrame(pixelSize: CGSize(width: image.width, height: image.height),
                                       visibleFrame: region.screen?.visibleFrame ?? region.screenFrame)
        let pin = pinImage?(image, frame)
        if pin != nil { captureHistory.record(image) }
        pin?.onEdit = { [weak self] image in
            guard let self, !self.isBusy, !self.isCapturing, !self.mediaActive else { return false }
            self.setDocument(ImageDocument(image: image), navigate: false); self.page = .image; self.showWindow?()
            return true
        }
        return pin
    }

    func stopRecording() { recordingController?.requestStop() }
    func pauseOrResumeRecording() { recordingController?.pauseOrResume() }

    func recordingPreview(for window: NSWindow?) -> RecordingController? {
        if let recordingController, recordingController.ownsPreview(window) { return recordingController }
        return pinnedRecordings.first { $0.ownsPreview(window) }
    }

    var pinnedRecordingRequiringAttention: RecordingController? {
        pinnedRecordings.first { $0.isExporting || $0.hasUnsavedArtifact }
    }

    func closePinnedRecordings() {
        for recording in pinnedRecordings { recording.closeForApplicationTermination() }
    }

    func disablePinCloseConfirmation() {
        guard settings.confirmBeforeClosingPins else { return }
        settings.confirmBeforeClosingPins = false
        saveSettings()
    }

    private func disableRecordingDiscardConfirmation() {
        guard settings.confirmBeforeDiscardingRecording else { return }
        settings.confirmBeforeDiscardingRecording = false
        saveSettings()
    }

    func captureFailed(_ failure:Error, session:CaptureCoordinator) {
        // A canceled/older capture must not reopen UI or overwrite a newer session.
        guard coordinator === session else { return }
        session.cancel()
        let e = failure as NSError
        let permissionIssue = ScreenCapturePermission.isAccessFailure(e)
        let message = permissionIssue ? ScreenCapturePermission.accessFailureMessage : "截图失败（\(e.domain) \(e.code)）：\(e.localizedDescription)"
        error = message; screenCapturePermissionIssue = permissionIssue
        status = permissionIssue ? "屏幕权限尚未生效" : "截图失败"
        onCaptureFailure?(message, permissionIssue)
    }
    func openScreenCaptureSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
        setScreenCapturePermissionGuideVisible?(true)
    }
    func revealCurrentApplication() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
    func captureDisplay() { captureRegion(selectDisplay: true) }
    func setImage(_ image: CGImage) {
        setDocument(ImageDocument(image: image))
    }
    private var annotationSaveTask: Task<Void, Never>?
    /// Keeps the last chosen widths as the defaults for every later capture and
    /// edit. Saved after the slider settles, so a drag writes the store once.
    func rememberAnnotationDefaults(_ defaults: AnnotationDefaults) {
        settings.annotationDefaults = defaults
        annotationSaveTask?.cancel()
        annotationSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.flushAnnotationDefaults()
        }
    }
    func flushAnnotationDefaults() {
        guard annotationSaveTask != nil else { return }
        annotationSaveTask?.cancel(); annotationSaveTask = nil
        guard let store else { return }
        do { try store.save(settings) } catch { self.error = error.localizedDescription }
    }
    func setDocument(_ doc: ImageDocument, navigate: Bool = true) {
        doc.applyAnnotationDefaults(settings.annotationDefaults)
        doc.onAnnotationDefaultsChange = { [weak self, weak doc] in
            guard let doc else { return }
            self?.rememberAnnotationDefaults(doc.annotationDefaults)
        }
        task?.cancel(); translatedText = ""; sourceText = ""
        doc.onMutation = { [weak self] in
            self?.task?.cancel(); self?.translatedText = ""; self?.sourceText = ""
            self?.status = "图片已修改，请重新识别当前内容"
        }
        document = doc; if navigate { page = .image }; status = "\(doc.image.width) × \(doc.image.height) px"
    }
    @discardableResult func openImage(showFailure: Bool = false) -> Bool {
        let focus = DialogFocus()
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { focus.restore(); return false }
        do {
            let limits = ScrollCaptureLimits()
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
                  limits.allows(width: width, height: height) else {
                throw CoreError.message("图片不能超过 \(limits.maxPixels / 1_000_000) MP 或最长边 \(limits.maxEdge) px。")
            }
            guard let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CoreError.message("无法读取该图片。") }
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
            if orientation == 1 { setImage(raw) }
            else {
                let oriented = CIImage(cgImage: raw).oriented(forExifOrientation: orientation)
                guard let image = CIContext().createCGImage(oriented, from: oriented.extent) else { throw CoreError.message("图片方向转换失败。") }; setImage(image)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            if showFailure {
                let alert = NSAlert(error: error)
                alert.messageText = "无法打开图片"
                alert.runModal()
            }
            focus.restore()
            return false
        }
    }
    func copyImage(_ snapshot: ImageDocument? = nil, to board: NSPasteboard = .general) {
        guard let document = snapshot ?? document else { return }
        document.commitPendingText?()
        guard let image = document.flattened() else { return }
        imageCopyTask?.cancel()
        // NSImage's uncompressed TIFF can exceed the pasteboard's per-item limit.
        if image.width * image.height >= 64_000_000 {
            let count = board.changeCount
            let record = snapshot != nil
            imageCopyTask = Task {
                guard !Task.isCancelled else { return }
                let data = await Task.detached(priority: .userInitiated) { ImageExport.encoded(image, jpeg: false) }.value
                guard !Task.isCancelled, board.changeCount == count else { return }
                guard let data else { error = "图片编码失败。"; return }
                board.clearContents()
                guard board.setData(data, forType: .png) else { error = "写入剪贴板失败，请保存为 PNG 文件。"; return }
                status = "图片已复制"
                if record { captureHistory.record(image) }
            }
            return
        }
        board.clearContents()
        if board.writeObjects([NSImage(cgImage: image, size: document.size)]) {
            status = "图片已复制"
            if snapshot != nil { captureHistory.record(image) }
        } else { error = "写入剪贴板失败。" }
    }
    func saveImage(_ snapshot: ImageDocument? = nil) {
        guard let document = snapshot ?? document else { return }
        document.commitPendingText?()
        guard let image = document.flattened() else { return }
        let panel = NSSavePanel()
        let supportsJPEG = ImageExport.supportsJPEG(image)
        panel.allowedContentTypes = supportsJPEG ? [.png, .jpeg] : [.png]
        panel.nameFieldStringValue = "InkTray-\(Int(Date().timeIntervalSince1970)).\(supportsJPEG ? settings.imageFormat : "png")"
        panel.canCreateDirectories = true
        let focus = DialogFocus()
        let response = panel.runModal()
        focus.restore()
        guard response == .OK, let url = panel.url else { return }
        saveImage(image, to: url, record: snapshot != nil)
    }
    func saveImage(_ image: CGImage, to url: URL, record: Bool) {
        let recordHistory = record ? captureHistory.recordAfterSave(image) : nil
        let id = UUID()
        saveFeedbackID = id
        ImageExport.save(image, to: url) { [weak self] error in
            guard let self else { return }
            if let error {
                if saveFeedbackID == id && !screenCapturePermissionIssue { self.error = error.localizedDescription }
                else { onTransientFeedback?("保存失败：\(error.localizedDescription)") }
                return
            }
            if saveFeedbackID == id { status = "已保存：\(url.lastPathComponent)" }
            recordHistory?()
        }
    }

    func recognize(thenTranslate: Bool = false) {
        recognize(document, screenshotDestination: nil, thenTranslate: thenTranslate)
    }

    func recognizeScreenshot(_ snapshot: ImageDocument, destination: ScreenshotOCRDestination = .clipboard) {
        recognize(snapshot, screenshotDestination: destination, thenTranslate: false)
    }

    private func recognize(_ requestedDocument: ImageDocument?, screenshotDestination: ScreenshotOCRDestination?, thenTranslate: Bool) {
        requestedDocument?.commitPendingText?()
        guard !mediaActive else { error = "请先完成长截图或停止录制，再识别文字。"; return }
        guard !isBusy, let doc = requestedDocument else { return }
        let copiesToClipboard = screenshotDestination == .clipboard
        let config = settings.ocr
        guard config.mode != .remoteAPI else {
            error = EngineMode.remoteUnavailableMessage
            if copiesToClipboard { onTransientFeedback?("请先切换到可用的文字识别引擎") }
            return
        }
        guard let image = doc.flattened() else {
            if copiesToClipboard { onTransientFeedback?("无法读取截图") }
            return
        }
        let revision = doc.revision, inputVersion = inputRevision, localOnly = settings.localOnly
        let languageHint = copiesToClipboard ? "auto" : sourceLanguage
        let requestPage = page
        error = nil; isBusy = true; taskKind = "ocr"
        status = screenshotDestination == nil ? "正在识别当前图片…" : "正在识别截图…"
        task = Task {
            defer { if taskKind == "ocr" { isBusy = false; taskKind = "" } }
            do {
                let key = config.mode == .systemOCR ? "" : try modelCredential("ocr")
                let result = try await client.recognize(image, config: config, credential: key, localOnly: localOnly, languageHint: languageHint)
                try Task.checkCancellation()
                guard doc.revision == revision else { return }
                if copiesToClipboard {
                    if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        status = "截图中没有检测到文字"
                    } else if copyText(result) {
                        status = "已复制识别文字"
                    } else {
                        status = "写入剪贴板失败"
                    }
                    onTransientFeedback?(status)
                    return
                }
                guard inputRevision == inputVersion else { return }
                if screenshotDestination == .translation {
                    guard page == requestPage else { return }
                    guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        status = "截图中没有检测到文字"
                        error = status
                        return
                    }
                    // The snapshot stays separate until OCR succeeds. Adoption
                    // must not cancel the recognition task applying its result.
                    task = nil
                    setDocument(doc, navigate: false)
                } else {
                    guard document === doc else { return }
                }
                sourceText = result; translatedText = ""; showSourceImage = true
                if screenshotDestination == nil { page = .translation }
                status = result.isEmpty ? "图片中没有检测到文字" : "已识别 \(result.count) 字符 · \(config.mode == .systemOCR ? "系统 OCR" : config.model)"
                if thenTranslate && !result.isEmpty { isBusy = false; taskKind = ""; translate(); return }
            } catch is CancellationError { status = "已取消识别" }
            catch {
                if Task.isCancelled {
                    status = "已取消识别"
                } else {
                    self.error = error.localizedDescription
                    status = "识别失败"
                    if copiesToClipboard { onTransientFeedback?("文字识别失败，请检查识别引擎") }
                }
            }
        }
    }
    func translateImageInPlace(_ image: CGImage,
                               onProgress: (@MainActor @Sendable (CaptureTranslationOverlay) -> Void)? = nil) async throws -> CaptureTranslationOverlay {
        guard translationReady else { throw CoreError.message("请先连接翻译引擎并选择模型。") }
        let ocrConfig = settings.ocr
        guard ocrConfig.mode != .remoteAPI else { throw CoreError.message(EngineMode.remoteUnavailableMessage) }
        let translationConfig = settings.translation
        let localOnly = settings.localOnly
        let source = sourceLanguage
        let target = targetLanguage
        let domain = translationDomain
        let translationKey = try translationCredential(translationConfig)

        func withLanguages(_ overlay: CaptureTranslationOverlay) -> CaptureTranslationOverlay {
            var result = overlay
            result.sourceLanguage = source
            result.targetLanguage = EngineClient.resolvedTargetLanguage(for: overlay.sourceText, source: source, selectedTarget: target)
            result.domain = domain
            return result
        }

        @Sendable func visionLines() async throws -> [RecognizedTextBlock] {
            let recognition = Task.detached(priority: .userInitiated) {
                try SystemOCR.recognizeBlocks(image, languageHint: source, mergeParagraphs: false)
            }
            return try await withTaskCancellationHandler(
                operation: { try await recognition.value },
                onCancel: { recognition.cancel() }
            )
        }

        let blocks: [RecognizedTextBlock]
        let original: String
        if ocrConfig.mode == .systemOCR {
            blocks = SystemOCR.mergeParagraphBlocks(try await visionLines())
            original = blocks.map(\.text).joined(separator: "\n")
        } else {
            let ocrKey = try modelCredential("ocr")
            // Run Vision line geometry in parallel with the local OCR model so
            // positioning adds no serial latency once the model responds.
            async let modelRecognition = client.recognize(image, config: ocrConfig, credential: ocrKey,
                                                          localOnly: localOnly, languageHint: source)
            async let layoutLines = try? await visionLines()
            let recognized = try await modelRecognition
            try Task.checkCancellation()
            let modelText = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = await layoutLines ?? []
            if let located = SystemOCR.locateModelText(modelText, using: lines) {
                blocks = located
                original = modelText
            } else if !lines.isEmpty {
                // The model returns plain text. If it disagrees with the image's line geometry,
                // use the positioned recognition result so translations still align to the screenshot.
                blocks = SystemOCR.mergeParagraphBlocks(lines)
                original = blocks.map(\.text).joined(separator: "\n")
            } else {
                blocks = []
                original = modelText
            }
        }
        try Task.checkCancellation()
        guard !original.isEmpty else {
            return CaptureTranslationOverlay(blocks: [], sourceText: "", translatedText: "")
        }
        if !blocks.isEmpty {
            let overlay = withLanguages(.make(image: image, blocks: blocks,
                                               translatedBlocks: Array(repeating: "", count: blocks.count), sourceText: original))
            return try await translateParagraphs(overlay, indices: Array(blocks.indices), config: translationConfig,
                                                 credential: translationKey, localOnly: localOnly, onProgress: onProgress)
        }
        let translated = try await client.translate(original, source: source, target: target,
                                                    config: translationConfig, credential: translationKey,
                                                    localOnly: localOnly, domain: domain)
        try Task.checkCancellation()
        return withLanguages(.unpositioned(sourceText: original, translatedText: translated))
    }

    private func translateParagraphs(_ overlay: CaptureTranslationOverlay, indices: [Int],
                                     config: EngineConfig, credential: String, localOnly: Bool,
                                     onProgress: (@MainActor @Sendable (CaptureTranslationOverlay) -> Void)?) async throws -> CaptureTranslationOverlay {
        let translations = try await client.translateBlocks(
            indices.map { overlay.blocks[$0].sourceText }, source: overlay.sourceLanguage, target: overlay.targetLanguage,
            config: config, credential: credential, localOnly: localOnly, domain: overlay.domain
        ) { results in
            if !Task.isCancelled { onProgress?(overlay.updating(indices, translations: results)) }
        }
        try Task.checkCancellation()
        return overlay.updating(indices, translations: translations)
    }

    func translate() {
        guard !mediaActive else { error = "请先完成长截图或停止录制，再开始翻译。"; return }
        guard !isBusy, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard translationReady else { error = "请先连接翻译引擎并选择模型。"; return }
        let revision = inputRevision, input = sourceText, config = settings.translation, localOnly = settings.localOnly
        let source = sourceLanguage, target = targetLanguage, domain = translationDomain
        error = nil; isBusy = true; taskKind = "translation"; status = "正在翻译…"; translatedText = ""
        task = Task {
            defer { isBusy = false; taskKind = "" }
            do {
                let key = try translationCredential(config)
                let result = try await client.translate(input, source: source, target: target, config: config, credential: key, localOnly: localOnly, domain: domain)
                try Task.checkCancellation(); guard inputRevision == revision else { return }
                translatedText = result; status = "翻译完成 · \(config.mode == .systemTranslation ? config.mode.title : config.model)"
                let resolvedTarget = EngineClient.resolvedTargetLanguage(for: input, source: source, selectedTarget: target)
                recordTranslation(sourceText: input, translatedText: result, source: source, target: resolvedTarget)
            } catch is CancellationError { status = "已取消翻译" }
            catch { if Task.isCancelled { status = "输入已变化，旧翻译已取消" } else { self.error = error.localizedDescription; status = "翻译失败" } }
        }
    }
    func loadTranslationHistory() {
        updateTranslationHistory { try $0.load() }
    }
    @discardableResult func removeTranslationHistoryEntry(_ entry: TranslationHistoryEntry) -> Bool {
        updateTranslationHistory { try $0.remove(id: entry.id) }
    }
    var canRestoreTranslation: Bool { !isBusy && !isCapturing && !mediaActive }
    func restoreTranslation(_ entry: TranslationHistoryEntry) {
        guard canRestoreTranslation else { return }
        sourceLanguage = entry.sourceLanguage
        targetLanguage = entry.targetLanguage
        sourceText = entry.sourceText
        translatedText = entry.translatedText
        showSourceImage = false
        error = nil
        status = "已打开翻译记录"
    }
    private func recordTranslation(sourceText: String, translatedText: String, source: String, target: String) {
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = TranslationHistoryEntry(sourceText: sourceText, translatedText: translatedText,
                                            sourceLanguage: source, targetLanguage: target)
        updateTranslationHistory { try $0.record(entry) }
    }
    @discardableResult private func updateTranslationHistory(_ update: (TranslationHistoryStore) throws -> [TranslationHistoryEntry]) -> Bool {
        do {
            guard let store else { throw StoreError.database }
            translationHistory = try update(TranslationHistoryStore(directory: store.directory))
            translationHistoryError = nil
            return true
        } catch {
            translationHistoryError = error.localizedDescription
            return false
        }
    }
    func cancelTask() { task?.cancel(); status = "正在取消，等待当前运行器结束…" }
    func translationInputsChanged() { inputRevision += 1; if taskKind == "translation" { task?.cancel() }; translatedText = "" }
    func saveSettings() {
        do { guard let store else { throw StoreError.database }; try store.save(settings); onSettingsChanged?(); status = "设置已保存" }
        catch { self.error = error.localizedDescription }
    }
    func loadModels(for key: String) {
        guard key == "ocr" || key == "translation" else { return }
        let config = key == "ocr" ? settings.ocr : settings.translation, localOnly = settings.localOnly
        guard config.mode != .remoteAPI else { probeStatus[key] = EngineMode.remoteUnavailableMessage; return }
        guard config.mode == .localService else { return }
        modelTasks[key]?.cancel()
        let requestID = UUID(), connection = ModelConnection(config, localOnly: localOnly)
        modelRequests[key] = requestID
        modelLoading.insert(key)
        probeStatus[key] = "正在读取模型列表…"
        modelTasks[key] = Task {
            defer {
                if modelRequests[key] == requestID {
                    modelRequests[key] = nil; modelTasks[key] = nil; modelLoading.remove(key)
                }
            }
            do {
                try Task.checkCancellation()
                let models = try await client.models(config: config, localOnly: localOnly, credential: modelCredential(key))
                try Task.checkCancellation()
                guard modelRequestIsCurrent(key, id: requestID, connection: connection) else { return }
                modelCache[connection] = models
                modelLists[key] = models
                if self.error != nil { self.error = nil }
                // Listing an ID does not prove that the model accepts images.
                // Keep model selection explicit for both OCR and translation.
                probeStatus[key] = models.isEmpty
                    ? "已连接，但服务未返回可选模型。请在 LM Studio 中检查模型是否可用。"
                    : "已连接 · \(models.count) 个模型"
            } catch {
                guard modelRequestIsCurrent(key, id: requestID, connection: connection) else { return }
                probeStatus[key] = Task.isCancelled || error is CancellationError ? "已取消读取模型列表" : error.localizedDescription
            }
        }
    }
    func cancelModelLoading(for key: String) {
        guard modelRequests[key] != nil else { return }
        modelTasks[key]?.cancel(); modelTasks[key] = nil; modelRequests[key] = nil; modelLoading.remove(key)
        probeStatus[key] = "已取消读取模型列表"
    }
    private func modelRequestIsCurrent(_ key: String, id: UUID, connection: ModelConnection) -> Bool {
        let current = key == "ocr" ? settings.ocr : settings.translation
        return modelRequests[key] == id && ModelConnection(current, localOnly: settings.localOnly) == connection
    }
    private func modelConnectionSettingsChanged(from old: UserSettings) {
        for key in ["ocr", "translation"] {
            let before = key == "ocr" ? old.ocr : old.translation
            let after = key == "ocr" ? settings.ocr : settings.translation
            let connection = ModelConnection(after, localOnly: settings.localOnly)
            guard ModelConnection(before, localOnly: old.localOnly) != connection else { continue }
            cancelModelLoading(for: key)
            modelLists[key] = modelCache[connection] ?? []
            probeStatus[key] = nil
        }
    }
    private func translationCredential(_ config: EngineConfig) throws -> String {
        config.mode == .localService ? try modelCredential("translation") : ""
    }
    var translationReady: Bool {
        let config = settings.translation
        return config.mode == .systemTranslation ||
            (config.mode == .localService && !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var effectiveTargetLanguage: String {
        EngineClient.resolvedTargetLanguage(for: sourceText, source: sourceLanguage, selectedTarget: targetLanguage)
    }
    func openSettings(_ section: SettingsSection = .general, on screen: NSScreen? = nil) {
        settingsSection = section
        page = .settings
        if let showSettingsWindow { showSettingsWindow(screen) }
        else { showWindow?() }
    }
    func updateShortcut(_ action: ShortcutAction, binding: ShortcutBinding?) {
        let old = settings.shortcuts
        var proposed = old; proposed[action.rawValue] = binding
        do {
            try ShortcutBinding.validate(proposed)
            try shortcuts.apply(proposed, checking: action)
            guard let store else { throw StoreError.database }
            var updated = settings; updated.shortcuts = proposed
            try store.save(updated); settings = updated
            shortcutFailure = false; shortcutMessage = "\(action.title)：\(binding == nil ? "已清除" : "已注册并保存")"
        } catch {
            _ = shortcuts.applyBestEffort(old); shortcutFailure = true; shortcutMessage = error.localizedDescription
        }
    }
    func swapLanguages() {
        guard sourceLanguage != "auto" else { return }
        let source = sourceLanguage, target = effectiveTargetLanguage, result = translatedText
        sourceLanguage = target; targetLanguage = source
        if !result.isEmpty { sourceText = result }
    }
    var canPickScreenColor: Bool { !isCapturing && !mediaActive && !screenColorPicker.isSampling }

    func pickScreenColor() {
        guard canPickScreenColor else { return }
        onTransientFeedback?(nil)
        screenColorPicker.pick { [weak self] color in
            guard let self, let color else { return }
            guard let value = settings.colorValueFormat.string(for: color) else {
                onTransientFeedback?("无法读取颜色")
                return
            }
            onTransientFeedback?(copyText(value) ? "已复制 \(value)" : "写入剪贴板失败")
        }
    }

    @discardableResult func copyText(_ text: String) -> Bool {
        textPasteboard.clearContents()
        guard textPasteboard.setString(text, forType: .string) else {
            error = "写入剪贴板失败。"
            return false
        }
        status = "文字已复制"
        return true
    }
}
