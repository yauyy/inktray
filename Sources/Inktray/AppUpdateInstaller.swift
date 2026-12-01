import AppKit
import Darwin
import Foundation
import InktrayCore
import Security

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

    static func prepare(version: String, package: AppUpdatePackage, client: AppUpdateClient) async throws -> PreparedAppUpdate {
        let installed = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let parent = installed.deletingLastPathComponent()
        let files = FileManager.default
        guard installed.pathExtension == "app",
              files.isWritableFile(atPath: parent.path),
              try installed.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true else {
            throw CoreError.message("请将映译放到「应用程序」或其他可写入的位置，再安装更新。")
        }
        let update = PreparedAppUpdate(id: UUID(), installed: installed, version: version)
        do {
            try files.createDirectory(at: update.directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        } catch {
            throw CoreError.message("无法在映译所在位置准备更新。可从发布页手动安装。")
        }

        do {
            let diskImage = update.directory.appendingPathComponent("update.dmg")
            try await client.download(package, to: diskImage)
            try copyApp(from: diskImage, to: update.candidate)
            try validate(update)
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
        try runTool("/usr/bin/ditto", [source.path, candidate.path], error: "无法复制更新安装包中的映译。")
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
              candidate.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == update.version,
              let installedArchitectures = installed.executableArchitectures,
              let candidateArchitectures = candidate.executableArchitectures, candidateArchitectures.count == 1,
              candidateArchitectures.allSatisfy(installedArchitectures.contains) else {
            throw CoreError.message("更新安装包的应用标识、版本或芯片架构不匹配。")
        }
        if let minimum = candidate.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
           !supports(minimum) {
            throw CoreError.message("这个更新需要 macOS \(minimum) 或更新版本。")
        }
        guard try certificate(for: update.installed) == certificate(for: update.candidate) else {
            throw CoreError.message("新版与当前应用的签名身份不同。请从发布页手动安装。")
        }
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

    private static func certificate(for bundle: URL) throws -> Data {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let certificates = (information as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            throw CoreError.message("无法验证应用的开发者签名。可从发布页手动安装。")
        }
        return SecCertificateCopyData(leaf) as Data
    }

    @MainActor static func complete(arguments: [String]) async -> Int32 {
        guard arguments.count == 2, let id = UUID(uuidString: arguments[0]),
              FileHandle.standardInput.readDataToEndOfFile() == Data([1]),
              let bundleID = Bundle.main.bundleIdentifier else { return 1 }
        let update = PreparedAppUpdate(id: id, installed: Bundle.main.bundleURL.resolvingSymlinksInPath(), version: arguments[1])
        var details = stat()
        guard lstat(update.directory.path, &details) == 0,
              details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              details.st_uid == geteuid(), details.st_mode & 0o077 == 0 else { return 1 }

        var swapped = false
        do {
            try requireStopped(update.installed, bundleID: bundleID)
            try validate(update)
            try swap(update)
            swapped = true
            try await launch(update.installed, argument: updatedArgument)
            update.discard()
            return 0
        } catch LaunchFailure.stillRunning {
            showFailure("映译未能重启。原应用保存在 \(update.candidate.path)。")
            return 1
        } catch {
            if swapped {
                do {
                    try requireStopped(update.installed, bundleID: bundleID)
                    try swap(update)
                } catch {
                    showFailure("映译未能重启。原应用保存在 \(update.candidate.path)。")
                    return 1
                }
            }
            update.discard()
            do {
                try await launch(update.installed, argument: failedArgument, forceNew: false)
            } catch {
                showFailure("映译未能自动重启。请从「应用程序」打开映译。")
            }
            return 1
        }
    }

    private static func requireStopped(_ installed: URL, bundleID: String) throws {
        let anotherInstance = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
            !$0.isTerminated && $0.processIdentifier != getpid()
                && $0.bundleURL?.resolvingSymlinksInPath().path == installed.path
        }
        guard !anotherInstance else { throw CoreError.message("映译的另一个进程仍在运行。") }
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

    @MainActor private static func launch(_ url: URL, argument: String, forceNew: Bool = true) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = forceNew
        config.arguments = [argument]
        let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        let deadline = ContinuousClock.now + .seconds(20)
        while !opened.isFinishedLaunching && !opened.isTerminated && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        guard opened.isFinishedLaunching, !opened.isTerminated, opened.processIdentifier != getpid(),
              opened.bundleURL?.resolvingSymlinksInPath().path == url.path else {
            if forceNew, !opened.isTerminated, opened.processIdentifier != getpid() {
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
