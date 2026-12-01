import Foundation
import CryptoKit
import Darwin

public struct AppUpdatePackage: Equatable, Sendable {
    public let downloadURL: URL
    public let sha256: String
    public let byteCount: Int64
}

public enum AppUpdateResult: Equatable, Sendable {
    case current
    case noRelease
    case available(version: String, page: URL, package: AppUpdatePackage?)
}

public struct AppUpdateClient {
    private let session: URLSession
    private let downloadSession: URLSession
    private static let maximumPackageSize: Int64 = 128 * 1024 * 1024

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.ephemeralSession(resourceTimeout: 20)
        downloadSession = session ?? Self.ephemeralSession(resourceTimeout: 180)
    }

    private static func ephemeralSession(resourceTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration)
    }

    public func check(repository: String, installedVersion: String, architecture: String? = nil) async throws -> AppUpdateResult {
        let path = repository.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        let characters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard path.count == 2, path.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(characters.contains)
        }) else {
            throw CoreError.message("尚未配置更新源。")
        }
        guard let installed = Self.version(installedVersion) else {
            throw CoreError.message("无法读取当前应用的版本号。")
        }

        let api = URL(string: "https://api.github.com/repos")!
        let metadata = api.appendingPathComponent(String(path[0])).appendingPathComponent(String(path[1]))
        let (data, status) = try await fetch(metadata.appendingPathComponent("releases").appendingPathComponent("latest"))
        if status == 404 {
            let (_, repositoryStatus) = try await fetch(metadata)
            if repositoryStatus == 200 { return .noRelease }
            if repositoryStatus == 404 { throw CoreError.message("无法访问更新仓库。") }
            throw Self.httpError(repositoryStatus)
        }
        guard status == 200 else { throw Self.httpError(status) }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, let available = Self.version(release.tag) else {
            throw CoreError.message("更新服务返回了无法识别的正式版本。")
        }
        guard installed.lexicographicallyPrecedes(available) else { return .current }

        let releases = URL(string: "https://github.com")!
            .appendingPathComponent(String(path[0])).appendingPathComponent(String(path[1]))
            .appendingPathComponent("releases")
        let version = available.map(String.init).joined(separator: ".")
        let page = releases.appendingPathComponent("tag").appendingPathComponent(release.tag)
        let package = Self.package(for: release, version: version, releases: releases, architecture: architecture ?? Self.nativeArchitecture)
        return .available(version: version, page: page, package: package)
    }

    public func download(_ package: AppUpdatePackage, to destination: URL,
                         progress: @Sendable (Int) async -> Void = { _ in }) async throws {
        guard destination.isFileURL else { throw CoreError.message("无法确定安装包的保存位置。") }

        var request = URLRequest(url: package.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("Inktray", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let redirects = DownloadRedirects(origin: package.downloadURL)
        do {
            let (bytes, response) = try await downloadSession.bytes(for: request, delegate: redirects)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  redirects.allows(http.url) else {
                throw CoreError.message("无法从 GitHub 下载安装包。")
            }
            guard http.expectedContentLength < 0 || http.expectedContentLength == package.byteCount else {
                throw CoreError.message("安装包大小与 GitHub 发布记录不符。")
            }

            let files = FileManager.default
            let staging = destination.deletingLastPathComponent().appendingPathComponent(".inktray-download-\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: staging) }
            let temporary = staging.appendingPathComponent("package.dmg")
            guard files.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CoreError.message("无法保存安装包。")
            }
            let file = try FileHandle(forWritingTo: temporary)
            defer { try? file.close() }

            let chunkSize = 64 * 1024
            var chunk = Data()
            chunk.reserveCapacity(chunkSize)
            var remaining = package.byteCount
            var lastPercent = 0
            var hasher = SHA256()
            for try await byte in bytes {
                guard remaining > 0 else { throw CoreError.message("安装包大小与 GitHub 发布记录不符。") }
                remaining -= 1
                chunk.append(byte)
                if chunk.count == chunkSize {
                    try Task.checkCancellation()
                    try file.write(contentsOf: chunk)
                    hasher.update(data: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    let percent = Int((package.byteCount - remaining) * 100 / package.byteCount)
                    if percent > lastPercent, percent < 100 {
                        lastPercent = percent
                        await progress(percent)
                    }
                }
            }
            guard remaining == 0 else { throw CoreError.message("安装包大小与 GitHub 发布记录不符。") }
            try file.write(contentsOf: chunk)
            hasher.update(data: chunk)
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == package.sha256 else { throw CoreError.message("安装包校验失败，请重新下载。") }
            try Task.checkCancellation()
            try file.close()
            try files.moveItem(at: temporary, to: destination)
            await progress(100)
        } catch let error as CoreError {
            throw error
        } catch {
            try Task.checkCancellation()
            if error is URLError { throw CoreError.message("无法下载安装包，请检查网络后重试。") }
            throw CoreError.message("无法保存安装包，请检查可用空间和目录权限。")
        }
    }

    public static var nativeArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        // A copy running under Rosetta can update to the native Apple Silicon build.
        var translated: Int32 = 0
        var size = MemoryLayout.size(ofValue: translated)
        let result = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
        return result == 0 && translated == 1 ? "arm64" : "x86_64"
        #else
        return ""
        #endif
    }

    private static func package(for release: Release, version: String, releases: URL, architecture: String) -> AppUpdatePackage? {
        guard architecture == "arm64" || architecture == "x86_64" else { return nil }
        let name = "Inktray-\(version)-macOS-\(architecture).dmg"
        let matching = release.assets.filter { $0.name == name }
        guard matching.count == 1, let asset = matching.first, asset.state == "uploaded", let size = asset.size,
              size > 0, size <= maximumPackageSize, let digest = asset.digest, digest.hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count).lowercased()
        guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }

        let downloadURL = releases.appendingPathComponent("download").appendingPathComponent(release.tag).appendingPathComponent(name)
        return AppUpdatePackage(downloadURL: downloadURL, sha256: hex, byteCount: size)
    }

    private func fetch(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Inktray", forHTTPHeaderField: "User-Agent")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw CoreError.message("无法连接更新服务，请检查网络后重试。")
        }
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              http.url?.host == url.host, data.count <= 1_048_576 else {
            throw CoreError.message("更新服务返回了无效响应。")
        }
        return (data, http.statusCode)
    }

    private static func httpError(_ code: Int) -> CoreError {
        if code == 429 { return .message("检查更新过于频繁，请稍后重试。") }
        return .message("暂时无法检查更新（HTTP \(code)），请稍后重试。")
    }

    private static func version(_ value: String) -> [UInt64]? {
        let number = value.first == "v" || value.first == "V" ? value.dropFirst() : value[...]
        let components = number.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3, components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return nil
        }
        let values = components.compactMap { UInt64($0) }
        return values.count == components.count ? values : nil
    }

    private struct Release: Decodable {
        let tag: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case draft, prerelease, assets
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            tag = try values.decode(String.self, forKey: .tag)
            draft = try values.decode(Bool.self, forKey: .draft)
            prerelease = try values.decode(Bool.self, forKey: .prerelease)
            assets = (try? values.decode([Asset].self, forKey: .assets)) ?? []
        }

        struct Asset: Decodable {
            let name: String
            let state: String?
            let size: Int64?
            let digest: String?
        }
    }
}

private final class DownloadRedirects: NSObject, URLSessionTaskDelegate {
    private let origin: URL

    init(origin: URL) { self.origin = origin }

    func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        if url == origin { return true }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com"].contains(url.host)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard request.httpMethod == "GET", allows(request.url) else {
            completionHandler(nil)
            return
        }
        var anonymous = request
        anonymous.httpShouldHandleCookies = false
        anonymous.setValue(nil, forHTTPHeaderField: "Authorization")
        anonymous.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(anonymous)
    }
}
