import Foundation

public enum AppUpdateResult: Equatable, Sendable {
    case current
    case noRelease
    case available(version: String, page: URL)
}

public struct AppUpdateClient {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: configuration)
    }

    public func check(repository: String, installedVersion: String) async throws -> AppUpdateResult {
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

        let page = URL(string: "https://github.com")!
            .appendingPathComponent(String(path[0])).appendingPathComponent(String(path[1]))
            .appendingPathComponent("releases").appendingPathComponent("tag").appendingPathComponent(release.tag)
        return .available(version: available.map(String.init).joined(separator: "."), page: page)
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

        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case draft, prerelease
        }
    }
}
