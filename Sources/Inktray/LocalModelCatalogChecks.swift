import AppKit
import Translation

/// Every model service request is intercepted by URLProtocol. The checks use
/// generated images for system OCR and never read the user's keychain.
@MainActor enum LocalModelCatalogChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        CatalogFixtureProtocol.reset()
        defer { CatalogFixtureProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogFixtureProtocol.self]
        let client = EngineClient(configuration: configuration)
        let config = EngineConfig(mode: .localService)
        let initial = Task { try await client.models(config: config, localOnly: true, credential: "fixture-key") }
        try await wait { CatalogFixtureProtocol.count == 1 }
        let request = CatalogFixtureProtocol.request(at: 0)
        try require(request?.url?.path == "/v1/models" && request?.httpMethod == "GET", "模型目录请求地址或方法错误")
        try require(request?.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key", "模型目录遗漏配置凭据")
        CatalogFixtureProtocol.respond(at: 0, json: "{\"data\":[{\"id\":\" model-b \"},{\"id\":\"model-a\"},{\"id\":\"model-a\"},{\"id\":\" \"},{\"object\":\"other\"}]}")
        let identifiers = try await initial.value
        try require(identifiers == ["model-a", "model-b"], "模型 ID 未去重或清理空白")

        let unauthorized = Task { try await client.models(config: config, localOnly: true, credential: "fixture-secret") }
        try await wait { CatalogFixtureProtocol.count == 2 }
        CatalogFixtureProtocol.respond(at: 1, status: 401, json: "{}")
        let authMessage = await failureMessage(unauthorized)
        try require(authMessage.contains("HTTP 401") && authMessage.contains("凭据") && !authMessage.contains("fixture-secret"), "认证错误信息缺失或泄漏凭据")

        let malformed = Task { try await client.models(config: config, localOnly: true, credential: "") }
        try await wait { CatalogFixtureProtocol.count == 3 }
        CatalogFixtureProtocol.respond(at: 2, json: "not JSON")
        try require(await failureMessage(malformed) == "服务响应过大或不是有效 JSON。", "无效响应未给出中文说明")

        let redirected = Task { try await client.models(config: config, localOnly: true, credential: "") }
        try await wait { CatalogFixtureProtocol.count == 4 }
        CatalogFixtureProtocol.respond(at: 3, status: 302, json: "{}", headers: ["Location": "https://example.invalid/models"])
        try require(await failureMessage(redirected).contains("已阻止服务重定向"), "重定向响应被当作模型目录")
        try require(CatalogFixtureProtocol.count == 4, "模型目录额外访问了重定向地址")

        let remote = EngineConfig(mode: .remoteAPI, baseURL: "https://example.invalid/v1", model: "fixture-model")
        for localOnly in [true, false] {
            let request = Task { try await client.models(config: remote, localOnly: localOnly, credential: "fixture-secret") }
            try require(await failureMessage(request) == EngineMode.remoteUnavailableMessage, "已停用的远端 API 仍可读取模型")
        }
        var invalidLocal = config; invalidLocal.baseURL = "https://example.invalid/v1"
        do { _ = try await client.models(config: invalidLocal, localOnly: true, credential: ""); throw failure("仅本机处理允许了非回环地址") }
        catch { try require(error.localizedDescription.contains("只允许回环地址"), "仅本机处理未保留回环限制") }
        try require(CatalogFixtureProtocol.count == 4, "被禁止的地址仍发出了请求")

        let model = AppModel(storeDirectory: directory.appendingPathComponent("model-catalog-database"), client: client, modelCredential: { _ in "" })
        model.settings.ocr = EngineConfig(mode: .localService, baseURL: "http://127.0.0.1:1234/ocr/v1")
        model.settings.translation = EngineConfig(mode: .localService, baseURL: "http://127.0.0.1:1234/translation/v1", model: "saved-translation")
        model.isBusy = true; model.status = "正在识别…"
        model.loadModels(for: "translation"); model.loadModels(for: "ocr")
        try await wait { CatalogFixtureProtocol.count == 6 }
        guard let translationRequest = CatalogFixtureProtocol.index(path: "/translation/v1/models", from: 4),
              let ocrRequest = CatalogFixtureProtocol.index(path: "/ocr/v1/models", from: 4) else { throw failure("独立模型请求未发出") }
        CatalogFixtureProtocol.respond(at: translationRequest, json: "{\"data\":[{\"id\":\"translation-a\"}]}")
        try await wait { !model.modelLoading.contains("translation") }
        try require(model.modelLoading.contains("ocr") && model.isBusy && model.status == "正在识别…", "读取模型影响了 OCR 任务或另一个目录请求")
        CatalogFixtureProtocol.respond(at: ocrRequest, json: "{\"data\":[{\"id\":\"text-only-model\"}]}")
        try await wait { model.modelLoading.isEmpty }
        try require(model.settings.ocr.model.isEmpty && model.settings.translation.model == "saved-translation", "读取目录擅自覆盖已选模型或为 OCR 选中未知能力模型")

        let ocrStatus = model.probeStatus["ocr"]
        model.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == 7 }
        CatalogFixtureProtocol.fail(at: 6, code: .cannotConnectToHost)
        try await wait { model.modelLoading.isEmpty }
        let connectionMessage = model.probeStatus["translation"] ?? ""
        try require(connectionMessage.contains("无法连接本地模型服务") && connectionMessage.contains("LM Studio") && connectionMessage.contains("1234/v1"), "连接失败没有中文启动指引")
        try require(model.modelLists["translation"] == ["translation-a"] && model.settings.translation.model == "saved-translation", "连接失败清空了已有目录或所选模型")
        try require(model.probeStatus["ocr"] == ocrStatus, "翻译服务错误覆盖了 OCR 连接状态")

        // Address changes invalidate the old request immediately. A replacement
        // request can finish first without the canceled completion overwriting it.
        model.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == 8 }
        model.settings.translation.baseURL = "http://127.0.0.1:1234/new/v1"
        model.settings.translation.model = "new-picked-model"
        try require(!model.modelLoading.contains("translation"), "地址改变未取消旧目录请求")
        model.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == 9 }
        CatalogFixtureProtocol.respond(at: 8, json: "{\"data\":[{\"id\":\"new-model\"}]}")
        try await wait { model.modelLoading.isEmpty }
        CatalogFixtureProtocol.respond(at: 7, json: "{\"data\":[{\"id\":\"stale-model\"}]}")
        try await Task.sleep(for: .milliseconds(20))
        try require(model.modelLists["translation"] == ["new-model"] && model.settings.translation.model == "new-picked-model", "过期请求覆盖了新目录或模型选择")
        model.settings.translation.baseURL = "http://127.0.0.1:1234/translation/v1"
        try require(model.modelLists["translation"] == ["translation-a"], "切回服务地址没有恢复对应缓存")

        model.loadModels(for: "ocr")
        try await wait { CatalogFixtureProtocol.count == 10 }
        model.settings.ocr.mode = .systemOCR
        CatalogFixtureProtocol.respond(at: 9, json: "{\"data\":[{\"id\":\"stale-ocr\"}]}")
        try require(!model.modelLoading.contains("ocr") && model.modelLists["ocr"] == [] && model.settings.ocr.model.isEmpty, "切换系统 OCR 后旧目录仍改变状态")

        model.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == 11 }
        model.cancelModelLoading(for: "translation")
        CatalogFixtureProtocol.fail(at: 10, code: .timedOut)
        try await Task.sleep(for: .milliseconds(20))
        try require(model.probeStatus["translation"] == "已取消读取模型列表" && model.modelLists["translation"] == ["translation-a"], "取消后旧错误覆盖了状态或目录")

        model.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == 12 }
        model.settings.localOnly = false
        CatalogFixtureProtocol.respond(at: 11, json: "{\"data\":[{\"id\":\"stale-policy-model\"}]}")
        try require(model.modelLoading.isEmpty && model.probeStatus["translation"] == nil, "处理范围改变未让旧请求失效")
        try require(model.isBusy && model.status == "正在识别…", "模型读取结束清除了当前 OCR 或翻译任务")

        let image = try inferenceFixture()
        var inferenceConfig = config; inferenceConfig.model = "fixture-model"
        // Exercise the production request routes, not only the catalog wrapper:
        // chat-based translation and image OCR must localize the same failures.
        for operation in ["catalog", "translation", "ocr"] {
            for code in [URLError.Code.cannotConnectToHost, .timedOut, .cancelled] {
                let index = CatalogFixtureProtocol.count
                let request = Task<String, Error> {
                    switch operation {
                    case "catalog": return try await client.models(config: inferenceConfig, localOnly: true, credential: "").joined(separator: ",")
                    case "translation": return try await client.translate("hello", source: "en", target: "zh-Hans", config: inferenceConfig, credential: "", localOnly: true)
                    default: return try await client.recognize(image, config: inferenceConfig, credential: "", localOnly: true)
                    }
                }
                try await wait { CatalogFixtureProtocol.count == index + 1 }
                CatalogFixtureProtocol.fail(at: index, code: code)
                do { _ = try await request.value; throw failure("\(operation) 网络失败被当作成功") }
                catch is CancellationError {
                    try require(code == .cancelled, "\(operation) 非取消错误被当作取消")
                } catch {
                    try require(code != .cancelled, "\(operation) 取消未转为 CancellationError")
                    let message = error.localizedDescription
                    try require(message.contains("LM Studio") && message.contains("1234/v1") &&
                                (code == .timedOut ? message.contains("超时") : message.contains("无法连接本地模型服务")),
                                "\(operation) 没有本地服务网络错误中文指引：\(message)")
                }
            }
        }

        let remoteIndex = CatalogFixtureProtocol.count
        let remoteTranslation = Task { try await client.translate("hello", source: "en", target: "zh-Hans", config: remote, credential: "", localOnly: false) }
        let remoteOCR = Task { try await client.recognize(image, config: remote, credential: "", localOnly: false) }
        try require(await failureMessage(remoteTranslation) == EngineMode.remoteUnavailableMessage, "已停用的远端 API 仍可翻译")
        try require(await failureMessage(remoteOCR) == EngineMode.remoteUnavailableMessage, "已停用的远端 API 仍可识别文字")
        try require(CatalogFixtureProtocol.count == remoteIndex, "旧版远端 API 配置仍发出了请求")

        let legacyDirectory = directory.appendingPathComponent("legacy-remote-database")
        var legacySettings = UserSettings()
        legacySettings.ocr = remote
        legacySettings.translation = remote
        legacySettings.localOnly = false
        try SettingsStore(directory: legacyDirectory).save(legacySettings)
        let legacyModel = AppModel(storeDirectory: legacyDirectory, client: client,
                                   modelCredential: { _ in throw failure("已停用的远端配置尝试读取密钥") })
        try require(legacyModel.settings.ocr == remote && legacyModel.settings.translation == remote
                    && !legacyModel.translationReady, "旧版远端设置无法读取或仍可翻译")
        legacyModel.document = ImageDocument(image: image)
        legacyModel.recognize()
        try require(!legacyModel.isBusy && legacyModel.error == EngineMode.remoteUnavailableMessage, "旧版远端 OCR 未提示切换引擎")
        legacyModel.loadModels(for: "translation")
        try require(legacyModel.modelLoading.isEmpty && legacyModel.probeStatus["translation"] == EngineMode.remoteUnavailableMessage,
                    "旧版远端设置仍尝试读取模型")

        let retryModel = AppModel(storeDirectory: directory.appendingPathComponent("inference-retry-database"),
                                  client: client, modelCredential: { _ in "" })
        retryModel.settings.translation = inferenceConfig
        retryModel.settings.ocr = inferenceConfig
        let rejectedError = "保留未受理任务的旧提示"
        let rejectedStart = CatalogFixtureProtocol.count
        retryModel.error = rejectedError; retryModel.sourceText = " \n "
        retryModel.translate()
        try require(retryModel.error == rejectedError && !retryModel.isBusy,
                    "空原文拒绝翻译时清除了旧提示")
        retryModel.sourceText = "hello"; retryModel.isBusy = true
        retryModel.translate()
        try require(retryModel.error == rejectedError, "忙碌拒绝翻译时清除了旧提示")
        retryModel.document = ImageDocument(image: image)
        retryModel.recognize()
        try require(retryModel.error == rejectedError && CatalogFixtureProtocol.count == rejectedStart,
                    "忙碌拒绝识别时清除了旧提示或仍发起了请求")
        retryModel.isBusy = false

        for operation in ["translation", "ocr"] {
            retryModel.error = "Could not connect to the server."
            let failedIndex = CatalogFixtureProtocol.count
            if operation == "translation" { retryModel.translate() } else { retryModel.recognize() }
            try require(retryModel.isBusy && retryModel.error == nil, "\(operation) 受理新任务时未清除旧横幅")
            try await wait { CatalogFixtureProtocol.count == failedIndex + 1 }
            CatalogFixtureProtocol.fail(at: failedIndex, code: .cannotConnectToHost)
            try await wait { !retryModel.isBusy }
            try require(retryModel.error?.contains("无法连接本地模型服务") == true,
                        "\(operation) 推理失败未显示中文连接错误")

            let successIndex = CatalogFixtureProtocol.count
            if operation == "translation" { retryModel.translate() } else { retryModel.recognize() }
            try require(retryModel.isBusy && retryModel.error == nil, "\(operation) 重试时仍保留旧错误横幅")
            try await wait { CatalogFixtureProtocol.count == successIndex + 1 }
            CatalogFixtureProtocol.respond(at: successIndex, json: "{\"choices\":[{\"message\":{\"content\":\"fixture recovered\"},\"finish_reason\":\"stop\"}]}")
            try await wait { !retryModel.isBusy }
            let result = operation == "translation" ? retryModel.translatedText : retryModel.sourceText
            try require(result == "fixture recovered" && retryModel.error == nil,
                        "\(operation) 重试成功后结果缺失或旧错误横幅仍在")
        }

        // Loopback session must bypass system HTTP/SOCKS proxies, surface JSON error details,
        // and clear a stale top-level error banner once loadModels succeeds.
        try require(await client.loopbackBypassesSystemProxy, "回环客户端未关闭系统代理")
        let errorDetailIndex = CatalogFixtureProtocol.count
        let errorDetailRequest = Task { try await client.translate("hello", source: "en", target: "zh-Hans", config: inferenceConfig, credential: "", localOnly: true) }
        try await wait { CatalogFixtureProtocol.count == errorDetailIndex + 1 }
        CatalogFixtureProtocol.respond(at: errorDetailIndex, status: 400, json: "{\"error\":{\"message\":\"This model does not support images\"}}")
        let detailMessage = await failureMessage(errorDetailRequest)
        try require(detailMessage.contains("HTTP 400") && detailMessage.contains("This model does not support images"),
                    "HTTP 错误未透出服务端错误摘要：\(detailMessage)")

        retryModel.error = "无法连接本地模型服务。"
        let reloadIndex = CatalogFixtureProtocol.count
        retryModel.loadModels(for: "translation")
        try await wait { CatalogFixtureProtocol.count == reloadIndex + 1 }
        CatalogFixtureProtocol.respond(at: reloadIndex, json: "{\"data\":[{\"id\":\"hy-mt2-1.8b\"}]}")
        try await wait { retryModel.modelLoading.isEmpty }
        try require(retryModel.error == nil, "读取模型成功后未清除旧错误横幅")

        try await verifyScreenshotOCRRouting(directory: directory, client: client, config: inferenceConfig, image: image)
        try await verifyFieldTranslation(model: retryModel, client: client, config: inferenceConfig)
        let targetDirectory = directory.appendingPathComponent("automatic-target-database-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: targetDirectory) }
        let targetModel = AppModel(storeDirectory: targetDirectory, client: client, modelCredential: { _ in "" })
        targetModel.settings.translation = inferenceConfig
        targetModel.settings.ocr = inferenceConfig
        try await verifyAutomaticTarget(model: targetModel, image: image, client: client, storeDirectory: targetDirectory)
        try await verifyOCRFilePaths(model: targetModel, client: client)
        try await verifyFileNamesAndVocabulary(model: targetModel, image: image)
        try await verifyPositionedScreenshotTranslation(model: targetModel, client: client, config: inferenceConfig)
        try await verifyIncrementalBatches(client: client, config: inferenceConfig)
        try await verifyStreamingBatchTranslation(client: client, config: inferenceConfig)
        let systemResult = try await verifySystemTranslation(directory: directory, client: client)

        return ["systemTranslation": systemResult, "requestAndCredentialFormat": "passed", "trimAndDeduplicateIDs": "passed", "localizedConnectionAndProtocolErrors": "passed",
                "localOnlyAndRedirectPolicy": "passed", "independentOCRAndTranslationCatalogs": "passed", "failureRetainsCatalogAndSelection": "passed",
                "noAutomaticOCRModelSelection": "passed", "addressModeAndPolicyChangesInvalidateRequests": "passed", "explicitCancellation": "passed",
                "catalogRestoredPerConnection": "passed", "inferenceTaskStateUntouched": "passed",
                "catalogTranslationOCRConnectionAndTimeoutMessages": "passed", "cancelledNetworkRequestsUseCancellationError": "passed",
                "legacyRemoteModeDisabledBeforeRequests": "passed", "inferenceRetryClearsOldErrorBeforeAndAfterSuccess": "passed",
                "loopbackBypassesSystemProxy": "passed", "httpErrorDetailSurfaced": "passed", "catalogSuccessClearsStaleError": "passed",
                "rejectedEmptyOrBusyInferencePreservesExistingError": "passed",
                "screenshotOCRRespectsOriginAndPreservesClipboardOnFailure": "passed",
                "systemOCRPixelFixtureRoutesToClipboardAndTranslation": "passed",
                "matchedLocalOCRBoundsAndSerialBatchRecovery": "passed",
                "boundedScreenshotBatchesPreserveProgressOnFailure": "passed",
                "streamingBatchTranslationAndMissingBracketRecovery": "passed",
                "fieldNamesTranslateWithoutChangingSourceOrEmbeddedCode": "passed",
                "automaticTargetManualOverrideAndOCR": "passed",
                "translationHistoryRecordsCompletedResultsAndRestoresOffline": "passed",
                "ocrFilePathCorrectionRequiresPixelEvidence": "passed",
                "fileNameTranslationAndVocabularyRetry": "passed",
                "embeddedFilePathsSurvivePageTranslation": "passed",
                "source": "URLProtocol fixtures and system OCR on generated pixels. No network, keychain access or external model inference."]
    }

    private static func verifySystemTranslation(directory: URL, client: EngineClient) async throws -> String {
        let count = CatalogFixtureProtocol.count
        let store = directory.appendingPathComponent("system-translation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: store) }
        let model = AppModel(storeDirectory: store, client: client, modelCredential: { _ in throw failure("系统翻译读取了密钥") })
        try require(model.settings.translation.mode == .systemTranslation && model.translationReady, "默认系统翻译未就绪")
        model.loadModels(for: "translation")
        try require(model.modelLoading.isEmpty, "系统模式读取了模型列表")
        model.settings.translation = EngineConfig(mode: .localService, model: "", instruction: "saved")
        model.saveSettings()
        let restored = try SettingsStore(directory: store).load()
        try require(restored.translation.mode == .systemTranslation && restored.translation.instruction == "saved",
                    "未配置模型的旧设置没有保留指令并启用系统翻译")
        model.settings = restored
        let same = try await client.translateBlocks(["Hello", "123"], source: "en", target: "en",
                                                    config: .translation, credential: "", localOnly: true)
        try require(same == ["Hello", "123"] && CatalogFixtureProtocol.count == count, "同语种翻译改变了原文或发出了请求")

        let en = Locale.Language(identifier: "en"), zh = Locale.Language(identifier: "zh-Hans")
        guard #available(macOS 26, *), await LanguageAvailability().status(from: en, to: zh) == .installed,
              await LanguageAvailability().status(from: zh, to: en) == .installed else {
            return "defaults and same-language passed; live check requires installed English and Chinese on macOS 26+"
        }
        for (input, target, pattern) in [("Good morning, how are you?", "zh-Hans", #"\p{Han}"#),
                                         ("今天天气很好。", "en", "[a-zA-Z]")] {
            model.sourceText = input
            model.translate()
            for _ in 0..<1500 where model.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            try require(!model.isBusy && model.error == nil && model.translatedText.range(of: pattern, options: .regularExpression) != nil &&
                        model.translationHistory.first?.targetLanguage == target, "系统翻译方向或记录异常：\(model.error ?? model.translatedText)")
        }
        model.sourceLanguage = "en"; model.targetLanguage = "zh-Hans"
        let lines = try await client.translate("Good morning!\nGood night!\n\nOpen /tmp/test.txt now.", source: "en", target: "zh-Hans",
                                               config: .translation, credential: "", localOnly: true).components(separatedBy: "\n")
        try require(lines.count == 4 && lines[2].isEmpty && lines[3].contains("/tmp/test.txt"), "系统翻译改变了空行或文件路径")
        let image = try filePathFixture(lines: ["Read the second page."])
        let overlay = try await model.translateImageInPlace(image)
        try require(overlay.blocks.count == 1 && overlay.translatedText.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                    "系统取字和翻译未生成定位译文")
        var progress: [String] = []
        let batch = try await client.translateBlocks(["Good morning!", "123", "Good night!"], source: "auto", target: "zh-Hans",
                                                      config: .translation, credential: "", localOnly: true) { progress = $0 }
        let validProgress = progress == [batch[0], "123", ""] || progress == ["", "123", batch[2]]
        try require(batch.count == 3 && validProgress && batch[1] == "123" && !batch[0].isEmpty && !batch[2].isEmpty &&
                    CatalogFixtureProtocol.count == count, "系统分段翻译顺序、进度或网络隔离异常")
        return "passed: installed en/zh-Hans, automatic direction, history, generated image OCR and positioned translation, progress"
    }

    private static func verifyScreenshotOCRRouting(directory: URL, client: EngineClient, config: EngineConfig, image: CGImage) async throws {
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let model = AppModel(storeDirectory: directory.appendingPathComponent("screenshot-ocr-database"),
                             client: client, modelCredential: { _ in "" }, textPasteboard: clipboard)
        model.settings.ocr = config
        let oldDocument = ImageDocument(image: image)
        let screenshot = ImageDocument(image: image)
        model.setDocument(oldDocument, navigate: false)
        model.sourceText = "翻译草稿"
        model.translatedText = "Translation draft"
        model.showSourceImage = true
        model.page = .settings
        var shows = 0
        var navigations = 0
        var feedback: [String] = []
        model.showWindow = { shows += 1 }
        model.onNavigate = { navigations += 1 }
        model.onTransientFeedback = { if let message = $0 { feedback.append(message) } }
        try require(clipboard.setString("原剪贴板", forType: .string), "未能创建 OCR 测试剪贴板")

        func complete(_ intent: CaptureAction, destination: ScreenshotOCRDestination = .clipboard) async throws -> Int {
            let index = CatalogFixtureProtocol.count
            let session = model.prepareCaptureSession(intent: intent, ocrDestination: destination)
            session.onFinish?(screenshot, .ocr, CGRect(x: 0, y: 0, width: image.width, height: image.height))
            try await wait { CatalogFixtureProtocol.count > index }
            return index
        }

        let toolbar = try await complete(.edit)
        respondWithText("已识别的文字", at: toolbar)
        try await wait { !model.isBusy }
        try require(clipboard.string(forType: .string) == "已识别的文字" && feedback.last == "已复制识别文字" &&
                    model.page == .settings && shows == 0 && navigations == 0 && model.document === oldDocument &&
                    model.sourceText == "翻译草稿" && model.translatedText == "Translation draft" && model.showSourceImage,
                    "普通截图工具栏 OCR 未直接复制，或改变了已有工作界面")

        let hotkey = try await complete(.ocr)
        model.page = .translation
        model.sourceText = "识别期间新写的草稿"
        let navigationAfterManualChange = navigations
        respondWithText("菜单或快捷键的结果", at: hotkey)
        try await wait { !model.isBusy }
        let expectedClipboard = "菜单或快捷键的结果"
        try require(clipboard.string(forType: .string) == expectedClipboard && model.sourceText == "识别期间新写的草稿" &&
                    navigations == navigationAfterManualChange && shows == 0 && model.document === oldDocument,
                    "快捷键 OCR 受翻译页面或原文变化影响")

        for (response, expectedFeedback) in [("   ", "截图中没有检测到文字"), (nil, "文字识别失败，请检查识别引擎")] {
            let index = try await complete(.ocr)
            if let response { respondWithText(response, at: index) }
            else { CatalogFixtureProtocol.fail(at: index, code: .cannotConnectToHost) }
            try await wait { !model.isBusy }
            try require(clipboard.string(forType: .string) == expectedClipboard && feedback.last == expectedFeedback &&
                        shows == 0 && navigations == navigationAfterManualChange,
                        "截图 OCR 无结果或失败时覆盖了剪贴板、打开了窗口或缺少反馈")
        }

        let canceled = try await complete(.ocr)
        let beforeCancelFeedback = feedback
        model.cancelTask()
        respondWithText("已取消的识别文本", at: canceled)
        try await wait { !model.isBusy }
        try require(clipboard.string(forType: .string) == expectedClipboard && beforeCancelFeedback == feedback,
                    "取消 OCR 后复制了迟到结果或误报成功")

        let superseded = try await complete(.ocr, destination: .translation)
        model.page = .settings
        respondWithText("离开翻译窗口后的结果", at: superseded)
        try await wait { !model.isBusy }
        try require(model.page == .settings && model.sourceText == "识别期间新写的草稿" && model.document === oldDocument && shows == 0,
                    "OCR 结果覆盖了切换页面后的翻译草稿")

        model.page = .translation
        let beforeTranslationNavigation = navigations
        let translation = try await complete(.translate, destination: .translation)
        respondWithText("从翻译窗口发起的截图原文", at: translation)
        try await wait { !model.isBusy }
        try require(clipboard.string(forType: .string) == expectedClipboard && shows == 0 &&
                    model.document === screenshot && model.sourceText == "从翻译窗口发起的截图原文" &&
                    model.translatedText.isEmpty && model.showSourceImage && navigations == beforeTranslationNavigation,
                    "翻译窗口截图取字未带回原文，或错误地改动了剪贴板")

        model.settings.ocr = .ocr
        let fixtureText = "SCREEN OCR 98241"
        let fixtureImage = try filePathFixture(lines: [fixtureText])
        let fixtureDocument = ImageDocument(image: fixtureImage)
        let fixtureFrame = CGRect(x: 0, y: 0, width: fixtureImage.width, height: fixtureImage.height)
        let ordinary = model.prepareCaptureSession(intent: .ocr)
        ordinary.onFinish?(fixtureDocument, .ocr, fixtureFrame)
        try await wait { !model.isBusy }
        try require(clipboard.string(forType: .string) == fixtureText && model.document === screenshot &&
                    model.sourceText == "从翻译窗口发起的截图原文" && shows == 0,
                    "系统 OCR 普通截图未复制文字，或覆盖了翻译原文")

        try require(clipboard.setString(expectedClipboard, forType: .string), "未能恢复 OCR 测试剪贴板")
        let fromTranslation = model.prepareCaptureSession(intent: .ocr, ocrDestination: .translation)
        fromTranslation.onFinish?(fixtureDocument, .ocr, fixtureFrame)
        try await wait { !model.isBusy }
        try require(model.sourceText == fixtureText && model.document === fixtureDocument &&
                    clipboard.string(forType: .string) == expectedClipboard && shows == 0,
                    "系统 OCR 从翻译窗口截图未填入原文，或覆盖了剪贴板")
    }

    private static func verifyOCRFilePaths(model: AppModel, client: EngineClient) async throws {
        model.sourceLanguage = "auto"
        model.targetLanguage = "auto"
        let stem = "Sources/Inktray/AppModel"
        let misread = stem + ".swiftt"
        for suffix in ["swift", "swiftt"] {
            let visiblePath = "\(stem).\(suffix)"
            let image = try filePathFixture(lines: [visiblePath])
            let index = CatalogFixtureProtocol.count
            let capture = Task { try await model.translateImageInPlace(image) }
            defer { capture.cancel() }
            try await wait { CatalogFixtureProtocol.count > index }
            respondWithText(misread, at: index)
            try await wait { CatalogFixtureProtocol.count > index + 1 }
            try require(try chatMessage(at: index + 1, role: "user") == "App Model", "截图文件路径没有按文件名查词")
            respondWithText("应用模型", at: index + 1)
            let overlay = try await capture.value
            try require(overlay.sourceText == visiblePath && overlay.translatedText == "应用模型（.\(suffix)）",
                        "截图翻译的路径后缀与图中不符：\(overlay.sourceText)，\(overlay.translatedText)")
        }

        let corrected = stem + ".swift"
        let image = try filePathFixture(lines: ["File to review:", corrected, "Keep this spacing."])
        let config = model.settings.ocr
        let index = CatalogFixtureProtocol.count
        let scan = Task { try await client.recognize(image, config: config, credential: "", localOnly: true) }
        defer { scan.cancel() }
        try await wait { CatalogFixtureProtocol.count > index }
        CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"File to review:\n  \#(misread)\n\n\tKeep this spacing."},"finish_reason":"stop"}]}"#)
        try require(try await scan.value == "File to review:\n  \(corrected)\n\n\tKeep this spacing.",
                    "核对截图中的文件路径时未保留原 OCR 的分行和空格")
    }

    private static func verifyFileNamesAndVocabulary(model: AppModel, image: CGImage) async throws {
        model.sourceLanguage = "auto"
        model.targetLanguage = "auto"
        func start(_ source: String) async throws -> Int {
            let index = CatalogFixtureProtocol.count
            model.sourceText = source
            model.translate()
            try await wait { CatalogFixtureProtocol.count > index || !model.isBusy }
            return index
        }

        let path = "Sources/Inktray/Engines.swiftt"
        let result = "引擎（.swiftt）"
        let pathIndex = try await start(path)
        try require(try chatMessage(at: pathIndex, role: "user") == "Engines", "单独文件路径应只翻译文件名")
        respondWithText("引擎", at: pathIndex)
        try await wait { !model.isBusy }
        try require(model.sourceText == path && model.translatedText == result, "文件名译文或扩展名不符")

        let ocrIndex = CatalogFixtureProtocol.count
        let capture = Task { try await model.translateImageInPlace(image) }
        defer { capture.cancel() }
        try await wait { CatalogFixtureProtocol.count > ocrIndex }
        respondWithText(path, at: ocrIndex)
        try await wait { CatalogFixtureProtocol.count > ocrIndex + 1 }
        try require(try chatMessage(at: ocrIndex + 1, role: "user") == "Engines", "截图翻译没有提取文件名")
        respondWithText("引擎", at: ocrIndex + 1)
        let overlay = try await capture.value
        try require(overlay.sourceText == path && overlay.translatedText == result, "截图译文没有保留扩展名或原文")

        for protected in ["https://example.test/\(path)", "`\(path)`"] {
            let index = try await start(protected)
            try require(CatalogFixtureProtocol.count == index && model.translatedText == protected, "网址或显式代码路径未原样保留")
        }

        let word = "Orchestrator"
        let wordIndex = try await start(word)
        let first = try chatMessages(at: wordIndex)
        try require(first.first(where: { $0["role"] == "user" })?["content"] == word, "单词原文已被改写")
        respondWithText(word, at: wordIndex)
        try await wait { CatalogFixtureProtocol.count > wordIndex + 1 || !model.isBusy }
        let retry = try chatMessages(at: wordIndex + 1)
        try require(retry.first(where: { $0["role"] == "user" })?["content"] == word &&
                    retry.first(where: { $0["role"] == "system" })?["content"]?.localizedCaseInsensitiveContains("dictionary") == true && retry != first,
                    "单词原样返回后未使用词典提示重新翻译")
        respondWithText("编排器", at: wordIndex + 1)
        try await wait { !model.isBusy }
        try require(CatalogFixtureProtocol.count == wordIndex + 2 && model.sourceText == word && model.translatedText == "编排器", "单词重试结果未正确显示")

        model.settings.translation.instruction = "Preserve the user text exactly."
        let customIndex = try await start(word)
        respondWithText(word, at: customIndex)
        try await wait { CatalogFixtureProtocol.count > customIndex + 1 || !model.isBusy }
        try require(CatalogFixtureProtocol.count == customIndex + 1 && model.translatedText == word, "自定义提示不应触发词典式重试")

        let embeddedPath = "Sources/Inktray/AppModel.swift"
        let page = "Translation settings\n\(embeddedPath)\nApply changes."
        for instruction in ["", "Keep the directory path exact."] {
            model.settings.translation.instruction = instruction
            let requestPath = instruction.isEmpty ? "[[1]]" : embeddedPath
            let index = try await start(page)
            let messages = try chatMessages(at: index)
            let payload = messages.first(where: { $0["role"] == "user" })?["content"]
            try require(payload == "Translation settings\n\(requestPath)\nApply changes.",
                        "整页翻译未按当前指令处理文件路径")
            if !instruction.isEmpty {
                let prompt = messages.first(where: { $0["role"] == "system" })?["content"]
                try require(prompt == instruction + " Translation domain: \(model.translationDomain).", "自定义翻译提示被修改")
            }
            CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"翻译设置\n\#(requestPath)\n应用更改。"},"finish_reason":"stop"}]}"#)
            try await wait { !model.isBusy }
            try require(model.error == nil && model.sourceText == page && model.translatedText == "翻译设置\n\(embeddedPath)\n应用更改。",
                        "整页翻译未保留路径或换行")
        }
    }

    private static func verifyAutomaticTarget(model: AppModel, image: CGImage, client: EngineClient, storeDirectory: URL) async throws {
        func requireTarget(_ target: String, at index: Int, sourceHint: String? = nil) throws {
            let prompt = try chatMessage(at: index, role: "system")
            try require(prompt.contains("into \(EngineClient.languageDisplayName(target))."), "翻译请求没有使用目标语种 \(target)")
            if let sourceHint { try require(prompt.contains(sourceHint), "未将识别出的源语言告知引擎：\(sourceHint)") }
        }
        func translate(_ input: String, to target: String, result: String, sourceHint: String? = nil) async throws {
            model.sourceText = input
            try require(model.effectiveTargetLanguage == target, "原文处理后目标语种不符：\(input)")
            let previousHistory = model.translationHistory
            let index = CatalogFixtureProtocol.count
            model.translate()
            try await wait { CatalogFixtureProtocol.count > index || !model.isBusy }
            try requireTarget(target, at: index, sourceHint: sourceHint)
            respondWithText(result, at: index)
            try await wait { !model.isBusy }
            try require(model.error == nil && model.sourceText == input && model.translatedText == result,
                        "自动或手动目标语种的翻译结果未显示，或翻译改动了原文")
            guard let entry = model.translationHistory.first else { throw failure("翻译成功后缺少记录") }
            try require(model.translationHistoryError == nil && model.translationHistory.dropFirst().elementsEqual(previousHistory) &&
                        entry.sourceText == input && entry.translatedText == result &&
                        entry.sourceLanguage == model.sourceLanguage && entry.targetLanguage == target,
                        "翻译记录没有保存原文、译文及本次语种")
        }

        let simplified = "这是中文说明 productId"
        let traditional = "這是繁體中文翻譯測試，請保留原來的格式。"
        let english = "Look up the product ID in the catalog before saving the order."
        try require(model.targetLanguage == "auto", "新的翻译会话应默认自动选择目标语种")
        try await translate("翻译", to: "en", result: "Translation")
        try await translate("产品ID", to: "en", result: "Product ID")
        try await translate(simplified, to: "en", result: "Chinese instructions for productId")
        try await translate(traditional, to: "en", result: "Keep the original format in this translation test.")
        try await translate("翻訳", to: "zh-Hans", result: "翻译")
        try await translate("Bonjour", to: "zh-Hans", result: "你好", sourceHint: "French")
        try await translate("productId", to: "zh-Hans", result: "产品编号")
        try require(model.targetLanguage == "auto", "输入变化覆盖了自动模式")

        model.targetLanguage = "ja"
        try await translate(simplified, to: "ja", result: "製品番号の説明")
        try await translate(english, to: "ja", result: "製品番号を確認してください。")
        try require(model.targetLanguage == "ja", "替换原文覆盖了手动目标语种")
        model.targetLanguage = "auto"
        model.sourceLanguage = "en"
        try await translate(english, to: "zh-Hans", result: "保存订单前请核对产品编号。")

        let completedHistory = model.translationHistory
        let stale = CatalogFixtureProtocol.count
        model.translate()
        try await wait { CatalogFixtureProtocol.count > stale }
        model.targetLanguage = "de"
        respondWithText("过期的中文译文", at: stale)
        try await wait { !model.isBusy }
        try require(model.translatedText.isEmpty && model.translationHistory == completedHistory,
                    "目标改变后旧译文仍显示或写入了翻译记录")

        let canceled = CatalogFixtureProtocol.count
        model.translate()
        try await wait { CatalogFixtureProtocol.count > canceled }
        model.cancelTask()
        respondWithText("Canceled translation", at: canceled)
        try await wait { !model.isBusy }
        try require(model.sourceText == english && model.translatedText.isEmpty && model.translationHistory == completedHistory,
                    "主动取消翻译后修改了原文、显示了结果或写入了翻译记录")

        let reopened = AppModel(storeDirectory: storeDirectory, client: client, modelCredential: { _ in "" })
        reopened.sourceText = "尚未翻译的原文"
        reopened.loadTranslationHistory()
        try require(reopened.translationHistoryError == nil && reopened.translationHistory == completedHistory && reopened.sourceText == "尚未翻译的原文",
                    "重新打开记录时缺少记录或覆盖了编辑中的原文")
        guard let entry = reopened.translationHistory.first else { throw failure("重新启动后找不到最近一条翻译记录") }
        let beforeRestore = CatalogFixtureProtocol.count
        reopened.restoreTranslation(entry)
        try require(!reopened.isBusy && CatalogFixtureProtocol.count == beforeRestore &&
                    reopened.sourceText == english && reopened.translatedText == "保存订单前请核对产品编号。" &&
                    reopened.sourceLanguage == "en" && reopened.targetLanguage == "zh-Hans",
                    "恢复记录未还原原文、译文及语种，或再次启动了翻译")
        reopened.loadTranslationHistory()
        try require(reopened.translationHistory == completedHistory && model.sourceText == english,
                    "恢复记录改变了已保存的历史或原会话的原文")

        model.sourceLanguage = "auto"
        model.targetLanguage = "auto"
        let ocrIndex = CatalogFixtureProtocol.count
        let capture = Task { try await model.translateImageInPlace(image) }
        defer { capture.cancel() }
        try await wait { CatalogFixtureProtocol.count > ocrIndex }
        respondWithText(traditional, at: ocrIndex)
        try await wait { CatalogFixtureProtocol.count > ocrIndex + 1 }
        try requireTarget("en", at: ocrIndex + 1)
        respondWithText("Keep the original format.", at: ocrIndex + 1)
        let overlay = try await capture.value
        try require(overlay.sourceText == traditional && overlay.translatedText == "Keep the original format." &&
                    overlay.sourceLanguage == "auto" && overlay.targetLanguage == "en",
                    "原位截图翻译没有按识别到的中文选择目标")
        try require(model.sourceText == english && model.translationHistory == completedHistory,
                    "原位截图结果还未显示就写入了记录或覆盖了翻译窗口原文")

        model.sourceLanguage = "zh-Hant"
        try require(model.effectiveTargetLanguage == "en", "手动指定的原文语种未参与自动目标选择")
        model.swapLanguages()
        try require(model.sourceLanguage == "en" && model.targetLanguage == "zh-Hant", "交换语言没有使用解析后的目标语种")
    }

    private static func verifyFieldTranslation(model: AppModel, client: EngineClient, config: EngineConfig) async throws {
        model.targetLanguage = "zh-Hans"
        let cases = [
            (source: "  productId \t", instruction: "", request: "product ID", result: "  产品编号 \t"),
            (source: "Look up productId in the catalog.", instruction: "", request: "Look up productId in the catalog.", result: "请在目录中查找 productId。"),
            (source: "productId", instruction: "翻译字段名称", request: "productId", result: "产品编号")
        ]
        for sample in cases {
            let index = CatalogFixtureProtocol.count
            model.sourceText = sample.source
            model.settings.translation.instruction = sample.instruction
            model.translate()
            try await wait { CatalogFixtureProtocol.count > index || !model.isBusy }
            try require(try chatMessage(at: index, role: "user") == sample.request, "翻译请求内容与预期不符：\(sample.source)")
            let response = sample.result.trimmingCharacters(in: .whitespacesAndNewlines)
            respondWithText(response, at: index)
            try await wait { !model.isBusy }
            try require(model.error == nil && model.sourceText == sample.source && model.translatedText == sample.result,
                        "翻译结果、原文或空白不符：\(sample.source)")
        }

        model.settings.translation = config
        for (source, text) in [("auto", "`productId`"), ("zh-Hans", "productId")] {
            let index = CatalogFixtureProtocol.count
            model.sourceLanguage = source
            model.sourceText = text
            model.translate()
            try await wait { CatalogFixtureProtocol.count > index || !model.isBusy }
            try require(CatalogFixtureProtocol.count == index && model.translatedText == text, "显式代码或同语种文本应原样保留")
        }

        let blocks = ["user_id", "https://example.com/product", "createdAt", "42"]
        let index = CatalogFixtureProtocol.count
        let batch = Task { try await client.translateBlocks(blocks, source: "auto", target: "zh-Hans", config: config, credential: "", localOnly: true) }
        defer { batch.cancel() }
        try await wait { CatalogFixtureProtocol.count > index }
        let payload = try JSONSerialization.jsonObject(with: Data(chatMessage(at: index, role: "user").utf8)) as? [String]
        try require(payload == ["user ID", "created At"], "批量翻译请求没有按顺序处理独立字段名")
        CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"[\"用户编号\",\"创建时间\"]"},"finish_reason":"stop"}]}"#)
        try require(try await batch.value == ["用户编号", blocks[1], "创建时间", blocks[3]], "批量译文的顺序、网址或数字不符")
    }

    private static func verifyPositionedScreenshotTranslation(model: AppModel, client: EngineClient, config: EngineConfig) async throws {
        model.settings.ocr = config
        model.settings.translation = config
        model.sourceLanguage = "en"
        model.targetLanguage = "zh-Hans"
        let image = try filePathFixture(lines: ["Read the second page."])
        for (modelText, positionedText) in [("Read  the second page.", "Read  the second page."),
                                             ("Read the fifth page.", "Read the second page.")] {
            let index = CatalogFixtureProtocol.count
            let capture = Task { try await model.translateImageInPlace(image) }
            defer { capture.cancel() }
            try await wait { CatalogFixtureProtocol.count > index }
            respondWithText(modelText, at: index)
            try await wait { CatalogFixtureProtocol.count > index + 1 }
            try require(try chatMessage(at: index + 1, role: "user") == positionedText, "截图翻译没有使用能够定位的原文")
            respondWithText("阅读指定页面。", at: index + 1)
            let overlay = try await capture.value
            try require(overlay.sourceText == positionedText && overlay.translatedText == "阅读指定页面。" &&
                        overlay.blocks.count == 1 && overlay.blocks[0].sourceText == positionedText &&
                        !overlay.blocks[0].normalizedRect.isEmpty, "本地 OCR 失配后未能保留 Vision 识别出的行位置")
        }
        for count in [2, 7] {
            let inputs = (1...count).map { "Open page \($0)." }
            let index = CatalogFixtureProtocol.count
            let batch = Task { try await client.translateBlocks(inputs, source: "en", target: "zh-Hans", config: config,
                                                                credential: "", localOnly: true) }
            defer { batch.cancel() }
            try await wait { CatalogFixtureProtocol.count > index }
            let expected = (1...count).map { "打开第\($0)页。" }
            let alreadyTranslated: Int
            if count == 2 {
                CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"[\"打开第1页。\",\"\"]"},"finish_reason":"stop"}]}"#)
                alreadyTranslated = 1
            } else {
                respondWithText("Unexpected batch format", at: index)
                alreadyTranslated = 0
            }
            for offset in alreadyTranslated..<count {
                let retry = index + 1 + offset - alreadyTranslated
                try await wait { CatalogFixtureProtocol.count > retry }
                try require(CatalogFixtureProtocol.count == retry + 1 && (try chatMessage(at: retry, role: "user")) == inputs[offset],
                            "分段重试必须串行处理并保持原段顺序")
                respondWithText(expected[offset], at: retry)
            }
            try require(try await batch.value == expected && CatalogFixtureProtocol.count == index + 1 + count - alreadyTranslated,
                        "异常批次重试没有保留全部译文位置")
        }
    }

    private static func verifyIncrementalBatches(client: EngineClient, config: EngineConfig) async throws {
        let paragraph = String(repeating: "Review the document. ", count: 52)
        let inputs = (1...4).map { "Page \($0). " + paragraph }
        let first = CatalogFixtureProtocol.count
        var progress: [String] = []
        let batch = Task {
            try await client.translateBlocks(inputs, source: "en", target: "zh-Hans", config: config,
                                             credential: "", localOnly: true) { progress = $0 }
        }
        defer { batch.cancel() }
        for offset in 0...1 {
            let index = first + offset
            try await wait { CatalogFixtureProtocol.count > index }
            let content = try chatMessage(at: index, role: "user")
            let payload = try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String]
            try require(payload == Array(inputs[(offset * 2)..<(offset * 2 + 2)]), "长截图未按原文顺序分为两个小批次")
            if offset == 0 {
                CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"[\"第一段\",\"第二段\"]"},"finish_reason":"stop"}]}"#)
            } else {
                try require(progress == ["第一段", "第二段", "", ""], "第二批完成前未能先显示第一批译文")
                CatalogFixtureProtocol.fail(at: index, code: .timedOut)
            }
        }
        let failure = await failureMessage(batch)
        try require(failure.contains("超时") && progress == ["第一段", "第二段", "", ""] &&
                    CatalogFixtureProtocol.count == first + 2, "后续批次失败后丢失了已完成的段落，或重复请求")
    }

    private static func verifyStreamingBatchTranslation(client: EngineClient, config: EngineConfig) async throws {
        func sseEvent(_ delta: String) -> String {
            let payload = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": delta]]]])
            return "data: " + String(decoding: payload, as: UTF8.self) + "\n\n"
        }

        // Incremental SSE progress: first element displays before the second arrives,
        // and an omitted trailing `]` still completes without redundant serial retries.
        let index = CatalogFixtureProtocol.count
        var snapshots: [[String]] = []
        let streaming = Task {
            try await client.translateBlocks(["First paragraph.", "Second paragraph."], source: "en", target: "zh-Hans",
                                             config: config, credential: "", localOnly: true) { snapshots.append($0) }
        }
        defer { streaming.cancel() }
        try await wait { CatalogFixtureProtocol.count > index }
        CatalogFixtureProtocol.beginStream(at: index)
        CatalogFixtureProtocol.sendChunk(at: index, text: sseEvent("[\"第一段\", "))
        try await wait { snapshots.contains(["第一段", ""]) }
        CatalogFixtureProtocol.sendChunk(at: index, text: sseEvent("\"第二段\"") + "data: [DONE]\n\n")
        CatalogFixtureProtocol.finishStream(at: index)
        let translated = try await streaming.value
        try require(translated == ["第一段", "第二段"] && CatalogFixtureProtocol.count == index + 1,
                    "流式批量翻译未能逐段上屏，或在缺尾括号时多余重试")

        // If a stream finishes with the wrong element count, fall back cleanly to serial single-block translation.
        let mismatchIndex = CatalogFixtureProtocol.count
        let mismatched = Task {
            try await client.translateBlocks(["Alpha", "Beta"], source: "en", target: "zh-Hans",
                                             config: config, credential: "", localOnly: true)
        }
        defer { mismatched.cancel() }
        try await wait { CatalogFixtureProtocol.count > mismatchIndex }
        CatalogFixtureProtocol.beginStream(at: mismatchIndex)
        CatalogFixtureProtocol.sendChunk(at: mismatchIndex, text: sseEvent("[\"合并成一段\"]") + "data: [DONE]\n\n")
        CatalogFixtureProtocol.finishStream(at: mismatchIndex)
        try await wait { CatalogFixtureProtocol.count > mismatchIndex + 1 }
        try require(try chatMessage(at: mismatchIndex + 1, role: "user") == "Alpha", "流式项数不匹配未回退首段重译")
        respondWithText("阿尔法", at: mismatchIndex + 1)
        try await wait { CatalogFixtureProtocol.count > mismatchIndex + 2 }
        try require(try chatMessage(at: mismatchIndex + 2, role: "user") == "Beta", "流式项数不匹配未回退次段重译")
        respondWithText("贝塔", at: mismatchIndex + 2)
        try require(try await mismatched.value == ["阿尔法", "贝塔"], "流式项数不匹配回退后的结果不正确")

        // A stream that fails midway must not keep unverified items as finished paragraphs.
        let brokenIndex = CatalogFixtureProtocol.count
        var brokenProgress: [[String]] = []
        let broken = Task {
            try await client.translateBlocks(["One", "Two"], source: "en", target: "zh-Hans",
                                             config: config, credential: "", localOnly: true) { brokenProgress.append($0) }
        }
        defer { broken.cancel() }
        try await wait { CatalogFixtureProtocol.count > brokenIndex }
        CatalogFixtureProtocol.beginStream(at: brokenIndex)
        CatalogFixtureProtocol.sendChunk(at: brokenIndex, text: sseEvent("[\"一\", "))
        try await wait { brokenProgress.contains(["一", ""]) }
        CatalogFixtureProtocol.fail(at: brokenIndex, code: .timedOut)
        let brokenMessage = await failureMessage(broken)
        try require(brokenMessage.contains("超时") && brokenProgress.last == ["", ""],
                    "流式中途失败后仍保留了未经校验的译文")
    }

    private static func respondWithText(_ text: String, at index: Int) {
        CatalogFixtureProtocol.respond(at: index, json: #"{"choices":[{"message":{"content":"\#(text)"},"finish_reason":"stop"}]}"#)
    }

    private static func chatMessage(at index: Int, role: String) throws -> String {
        guard let content = try chatMessages(at: index).first(where: { $0["role"] == role })?["content"] else {
            throw failure("翻译请求缺少 \(role) 消息")
        }
        return content
    }

    private static func chatMessages(at index: Int) throws -> [[String: String]] {
        guard let request = CatalogFixtureProtocol.request(at: index) else { throw failure("翻译没有发出模型请求") }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let length = stream.read(&buffer, maxLength: buffer.count)
                if length <= 0 { break }
                data.append(contentsOf: buffer.prefix(length))
            }
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = body["messages"] as? [[String: String]] else {
            throw failure("翻译请求缺少消息")
        }
        return messages
    }

    private static func failureMessage<T>(_ task: Task<T, Error>) async -> String {
        do { _ = try await task.value; return "unexpected success" }
        catch { return error.localizedDescription }
    }
    private static func inferenceFixture() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw failure("无法创建离线 OCR 请求夹具") }
        return image
    }
    private static func filePathFixture(lines: [String]) throws -> CGImage {
        let width = 560, height = 40 + lines.count * 28
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("无法创建截图路径夹具")
        }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let font = NSFont(name: "Menlo-Regular", size: 16) ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 20, y: height - 37 - index * 28),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        guard let image = context.makeImage() else { throw failure("无法生成截图路径夹具") }
        return image
    }
    private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<250 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw failure("模型目录检查等待超时")
    }
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.local-model-catalog", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private final class CatalogFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var instances: [CatalogFixtureProtocol] = []
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.instances.append(self) } }
    override func stopLoading() { Self.lock.withLock { stopped = true } }
    static var count: Int { lock.withLock { instances.count } }
    static func reset() { lock.withLock { instances.removeAll() } }
    static func request(at index: Int) -> URLRequest? { lock.withLock { instances.indices.contains(index) ? instances[index].request : nil } }
    static func index(path: String, from start: Int) -> Int? { lock.withLock { instances.indices.dropFirst(start).first { instances[$0].request.url?.path == path } } }
    static func respond(at index: Int, status: Int = 200, json: String, headers: [String: String] = [:]) {
        guard let instance = active(at: index), let url = instance.request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        instance.client?.urlProtocol(instance, didReceive: response, cacheStoragePolicy: .notAllowed)
        instance.client?.urlProtocol(instance, didLoad: Data(json.utf8))
        instance.client?.urlProtocolDidFinishLoading(instance)
    }
    static func beginStream(at index: Int, status: Int = 200) {
        guard let instance = active(at: index), let url = instance.request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "text/event-stream; charset=utf-8"]) else { return }
        instance.client?.urlProtocol(instance, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    static func sendChunk(at index: Int, text: String) {
        guard let instance = active(at: index) else { return }
        instance.client?.urlProtocol(instance, didLoad: Data(text.utf8))
    }
    static func finishStream(at index: Int) {
        guard let instance = active(at: index) else { return }
        instance.client?.urlProtocolDidFinishLoading(instance)
    }
    static func fail(at index: Int, code: URLError.Code) {
        guard let instance = active(at: index) else { return }
        instance.client?.urlProtocol(instance, didFailWithError: URLError(code))
    }
    private static func active(at index: Int) -> CatalogFixtureProtocol? {
        lock.withLock { instances.indices.contains(index) && !instances[index].stopped ? instances[index] : nil }
    }
}
