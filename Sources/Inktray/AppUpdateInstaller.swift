import AppKit
import Darwin
import Foundation
import InktrayCore
import Security

enum AppUpdatePreparationProgress: Equatable, Sendable {
    case downloading(Int)
    case verifying
}

struct PreparedAppUpdate: Sendable {
    let id: UUID
    let installed: URL
    let version: String

    var directory: URL {
        installed.deletingLastPathComponent().appendingPathComponent(".inktray-update-\(id.uuidString)", isDirectory: true)
    }

    var candidate: URL { directory.appendingPathComponent("Inktray.app", isDirectory: true) }

    func discard() { try? FileManager.default.removeItem(at: directory) }

    func startHelper() throws -> FileHandle {
        guard let executable = Bundle.main.executableURL else {
            throw CoreError.message("无法启动更新进程。")
        }
        let exitSignal = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = [AppUpdateInstaller.helperArgument, id.uuidString, version]
        process.standardInput = exitSignal
        try process.run()
        // The app keeps the writing end until its process exits.
        return exitSignal.fileHandleForWriting
    }
}

enum AppUpdateInstaller {
    static let helperArgument = "--complete-app-update"
    static let updatedArgument = "--app-update-completed"
    static let failedArgument = "--app-update-failed"

    static func prepare(
        version: String, package: AppUpdatePackage, client: AppUpdateClient,
        progress: @escaping @Sendable (AppUpdatePreparationProgress) async -> Void
    ) async throws -> PreparedAppUpdate {
        let installed = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = installed.deletingLastPathComponent()
        let files = FileManager.default
        guard installed.pathExtension == "app",
              files.isWritableFile(atPath: parent.path),
              try installed.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true else {
            throw CoreError.message("请将 InkTray 放到「应用程序」或其他可写入的位置，再安装更新。")
        }
        let update = PreparedAppUpdate(id: UUID(), installed: installed, version: version)
        do {
            try files.createDirectory(at: update.directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        } catch {
            throw CoreError.message("无法在 InkTray 所在位置准备更新。可从发布页手动安装。")
        }

        do {
            let diskImage = update.directory.appendingPathComponent("update.dmg")
            try await client.download(package, to: diskImage) { percent in
                await progress(.downloading(percent))
            }
            try Task.checkCancellation()
            await progress(.verifying)
            try copyApp(from: diskImage, to: update.candidate)
            try Task.checkCancellation()
            try validate(update)
            try Task.checkCancellation()
            return update
        } catch {
            update.discard()
            throw error
        }
    }

    private static func copyApp(from diskImage: URL, to candidate: URL) throws {
        let mount = candidate.deletingLastPathComponent().appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try runTool("/usr/bin/hdiutil", ["attach", diskImage.path, "-readonly", "-nobrowse", "-noautoopen",
                                        "-mountpoint", mount.path], error: "无法挂载更新安装包。")
        var mounted = true
        defer { if mounted { try? detach(mount) } }
        let source = mount.appendingPathComponent("Inktray.app", isDirectory: true)
        try requireDirectory(source)
        try runTool("/usr/bin/ditto", [source.path, candidate.path], error: "无法复制更新安装包中的 InkTray。")
        try detach(mount)
        mounted = false
    }

    private static func detach(_ mount: URL) throws {
        try runTool("/usr/bin/hdiutil", ["detach", mount.path], error: "无法卸载更新安装包。")
    }

    private static func runTool(_ path: String, _ arguments: [String], error message: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CoreError.message(message) }
    }

    private static func requireDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else {
            throw CoreError.message("更新安装包中的应用结构无效。")
        }
    }

    private static func validate(_ update: PreparedAppUpdate) throws {
        try requireDirectory(update.installed)
        try requireDirectory(update.candidate)
        guard let installed = Bundle(url: update.installed), let candidate = Bundle(url: update.candidate),
              let identifier = installed.bundleIdentifier, candidate.bundleIdentifier == identifier,
              let current = installed.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              current.compare(update.version, options: .numeric) == .orderedAscending,
              candidate.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == update.version else {
            throw CoreError.message("安装包的应用标识或版本与本次更新不匹配。请重新检查更新。")
        }
        let architectures = ["arm64": CPU_TYPE_ARM64, "x86_64": CPU_TYPE_X86_64]
        guard let native = architectures[AppUpdateClient.nativeArchitecture],
              candidate.executableArchitectures == [NSNumber(value: native)] else {
            throw CoreError.message("安装包的芯片架构与这台 Mac 不匹配。请重新检查更新。")
        }
        if let minimum = candidate.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
           !supports(minimum) {
            throw CoreError.message("这个更新需要 macOS \(minimum) 或更新版本。")
        }
        try validateSigning(installed: update.installed, candidate: update.candidate)
    }

    private static func supports(_ minimum: String) -> Bool {
        let parts = minimum.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }
        guard (1...3).contains(parts.count), values.count == parts.count,
              values.allSatisfy({ $0 >= 0 }) else { return false }
        let padded = values + Array(repeating: 0, count: 3 - values.count)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: padded[0], minorVersion: padded[1], patchVersion: padded[2])
        )
    }

    private static func signedCode(at bundle: URL) throws -> (code: SecStaticCode, certificate: Data) {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let certificates = (information as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            throw CoreError.message("无法验证应用的开发者签名。可从发布页手动安装。")
        }
        return (code, SecCertificateCopyData(leaf) as Data)
    }

    private static func validateSigning(installed: URL, candidate: URL) throws {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let current = try signedCode(at: installed)
        let replacement = try signedCode(at: candidate)
        var requirement: SecRequirement?
        guard SecStaticCodeCheckValidity(current.code, flags, nil) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(current.code, [], &requirement) == errSecSuccess, let requirement else {
            throw CoreError.message("当前 InkTray 的签名校验失败。请从发布页重新安装。")
        }
        guard current.certificate == replacement.certificate else {
            throw CoreError.message("当前 InkTray 和发布版使用不同的签名。请从发布页安装正式版后再使用在线更新。")
        }
        // macOS can use the installed app's designated requirement to recognize existing permissions.
        guard SecStaticCodeCheckValidity(replacement.code, flags, requirement) == errSecSuccess else {
            throw CoreError.message("新版安装包未通过当前 InkTray 的签名校验。请重新下载安装包。")
        }
    }

    static func failureMessage(in arguments: [String]) -> String {
        guard let index = arguments.firstIndex(of: failedArgument), index + 1 < arguments.count,
              !arguments[index + 1].hasPrefix("--") else {
            return "更新未能完成，InkTray 已保留原版。请重新检查更新。"
        }
        return arguments[index + 1]
    }

    @MainActor static func complete(arguments: [String]) async -> Int32 {
        guard arguments.count == 2, let id = UUID(uuidString: arguments[0]),
              FileHandle.standardInput.readDataToEndOfFile() == Data([1]),
              let bundleID = Bundle.main.bundleIdentifier else { return 1 }
        let update = PreparedAppUpdate(id: id, installed: Bundle.main.bundleURL.resolvingSymlinksInPath(), version: arguments[1])
        var details = stat()
        guard lstat(update.directory.path, &details) == 0,
              details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              details.st_uid == geteuid(), details.st_mode & 0o077 == 0 else {
            if alreadyUpdated(update) { return 0 }
            await reportFailure("已保留原版。暂存的安装包无法读取，请重新下载更新。", at: update.installed, bundleID: bundleID)
            return 1
        }

        // A transaction can be claimed only once, even if it is retained after a failed rollback.
        let claim = open(update.directory.appendingPathComponent("installing").path,
                         O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard claim >= 0 else {
            if errno == EEXIST { return 0 }
            await reportFailure("已保留原版。无法写入更新暂存目录，请检查磁盘空间。", at: update.installed, bundleID: bundleID)
            return 1
        }
        close(claim)

        // The lock stays at a stable path while the two app bundles exchange names.
        let lock = update.installed.deletingLastPathComponent()
            .appendingPathComponent(".\(update.installed.lastPathComponent).update-lock")
        let fd = open(lock.path, O_RDONLY | O_CREAT | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            let alreadyInstalling = errno == EWOULDBLOCK
            update.discard()
            if alreadyInstalling { return 0 }
            await reportFailure("已保留原版。无法锁定安装位置，请检查该目录的写入权限。", at: update.installed, bundleID: bundleID)
            return 1
        }
        defer { close(fd) }
        if alreadyUpdated(update) {
            update.discard()
            return 0
        }

        var swapped = false
        do {
            // EOF can precede Launch Services publishing the old process's termination.
            try await waitForExit(at: update.installed, bundleID: bundleID)
            try validate(update)
            try swap(update)
            swapped = true
            try await launch(update.installed, arguments: [updatedArgument])
            update.discard()
            return 0
        } catch LaunchFailure.stillRunning {
            showFailure("InkTray 未能重启。原应用保存在 \(update.candidate.path)。")
            return 1
        } catch {
            let reason = error.localizedDescription
            if swapped {
                do {
                    try await waitForExit(at: update.installed, bundleID: bundleID)
                    try swap(update)
                } catch {
                    showFailure("\(reason) 原应用保存在 \(update.candidate.path)。")
                    return 1
                }
            }
            update.discard()
            let result = swapped ? "已恢复原版。" : "已保留原版。"
            await reportFailure(result + reason, at: update.installed, bundleID: bundleID)
            return 1
        }
    }

    private static func alreadyUpdated(_ update: PreparedAppUpdate) -> Bool {
        // Read from disk. Bundle.main may still cache the version that started this helper.
        let info = update.installed.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String else { return false }
        return version.compare(update.version, options: .numeric) != .orderedAscending
    }

    @MainActor private static func reportFailure(_ message: String, at installed: URL, bundleID: String) async {
        if isRunning(at: installed, bundleID: bundleID) {
            showFailure(message)
            return
        }
        do {
            try await launch(installed, arguments: [failedArgument, message])
        } catch {
            showFailure("\(message) 请重新打开 \(installed.path)。")
        }
    }

    private static func isRunning(at installed: URL, bundleID: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
            !$0.isTerminated && $0.processIdentifier != getpid()
                && $0.bundleURL?.resolvingSymlinksInPath().path == installed.path
        }
    }

    @MainActor private static func waitForExit(at installed: URL, bundleID: String) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while isRunning(at: installed, bundleID: bundleID) {
            guard ContinuousClock.now < deadline else {
                throw CoreError.message("此位置的 InkTray 仍在运行。请先退出其他 InkTray 进程，再重新安装更新。")
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private static func swap(_ update: PreparedAppUpdate) throws {
        let message = "无法替换应用。请检查「应用程序」的写入权限。"
        let parent = open(update.installed.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw CoreError.message(message) }
        defer { close(parent) }
        let staging = open(update.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { throw CoreError.message(message) }
        defer { close(staging) }
        // Anchor both names to their directories. /tmp and other ancestor aliases are valid.
        guard renameatx_np(parent, update.installed.lastPathComponent, staging, update.candidate.lastPathComponent,
                           UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
            throw CoreError.message(message)
        }
    }

    private enum LaunchFailure: Error { case stillRunning }

    @MainActor private static func launch(_ url: URL, arguments: [String]) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = arguments
        let opened: NSRunningApplication
        do {
            opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } catch {
            throw CoreError.message("macOS 未能启动 InkTray（\((error as NSError).code)）。")
        }
        guard opened.processIdentifier != getpid(), opened.bundleURL?.resolvingSymlinksInPath().path == url.path else {
            throw CoreError.message("macOS 未能在原安装位置启动 InkTray。")
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while !opened.isFinishedLaunching && !opened.isTerminated && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        guard opened.isFinishedLaunching, !opened.isTerminated else {
            if !opened.isTerminated {
                _ = opened.forceTerminate()
                let deadline = ContinuousClock.now + .seconds(3)
                while !opened.isTerminated && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                if !opened.isTerminated { throw LaunchFailure.stillRunning }
            }
            throw CoreError.message("新版应用未能启动。")
        }
    }

    @MainActor private static func showFailure(_ message: String) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "安装更新未完成"
        alert.informativeText = message
        alert.runModal()
    }
}
