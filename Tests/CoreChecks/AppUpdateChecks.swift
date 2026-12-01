import Foundation
import InktrayCore
import CryptoKit

func runAppUpdateChecks() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [UpdateFixture.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let updates = AppUpdateClient(session: session)

    let newer = try await updates.check(repository: "fixture/newer", installedVersion: "0.9.9")
    let page = URL(string: "https://github.com/fixture/newer/releases/tag/v0.10.0")!
    check(newer == .available(version: "0.10.0", page: page, package: nil), "Numeric update comparison and trusted release page")

    let same = try await updates.check(repository: "fixture/newer", installedVersion: "0.10.0")
    check(same == .current, "Equal versions are current")
    let older = try await updates.check(repository: "fixture/newer", installedVersion: "1.0.0")
    check(older == .current, "Older releases do not offer a downgrade")
    let none = try await updates.check(repository: "fixture/empty", installedVersion: "0.0.1")
    check(none == .noRelease, "A public repository with no release has its own result")

    for (repository, expected, name) in [
        ("fixture/missing", "无法访问更新仓库。", "A missing or inaccessible repository is not treated as current"),
        ("fixture/preview", "更新服务返回了无法识别的正式版本。", "Previews are not offered as stable updates"),
        ("fixture/bad-tag", "更新服务返回了无法识别的正式版本。", "Malformed release tags are rejected"),
        ("fixture/offline", "无法连接更新服务，请检查网络后重试。", "Update check reports network failures"),
        ("", "尚未配置更新源。", "Missing update source does not issue a request")
    ] {
        do {
            _ = try await updates.check(repository: repository, installedVersion: "0.0.1")
            check(false, name)
        } catch {
            check(error.localizedDescription == expected, name)
        }
    }

    let apple = try await fixturePackage(updates, repository: "packages", architecture: "arm64")
    let intel = try await fixturePackage(updates, repository: "packages", architecture: "x86_64")
    check(apple.downloadURL.absoluteString == "https://github.com/fixture/packages/releases/download/v0.10.0/Inktray-0.10.0-macOS-arm64.dmg"
          && apple.byteCount == 3 && apple.sha256 == fixtureDigest, "Apple packages use the exact validated GitHub asset")
    check(intel.downloadURL.lastPathComponent == "Inktray-0.10.0-macOS-x86_64.dmg", "Intel packages use the Intel asset")

    for (repository, architecture) in [("packages", "powerpc"), ("duplicate", "arm64"), ("malformed", "arm64"), ("too-large", "arm64"), ("not-uploaded", "arm64")] {
        let result = try await updates.check(repository: "fixture/\(repository)", installedVersion: "0.9.9", architecture: architecture)
        guard case .available(version: "0.10.0", page: _, package: nil) = result else {
            check(false, "Unusable \(repository) asset metadata preserves the release page")
            continue
        }
        check(true, "Unusable \(repository) asset metadata preserves the release page")
    }

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appendingPathComponent("valid.dmg")
    let progress = UpdateProgressLog()
    try await updates.download(apple, to: destination) { await progress.append($0) }
    let downloaded = try Data(contentsOf: destination)
    check(downloaded == Data("abc".utf8), "The validated installer is moved to its destination")
    let percentages = await progress.values
    check(percentages.last == 100, "A verified download reports completion")

    let large = try await fixturePackage(updates, repository: "cancellation", architecture: "arm64")
    let cancelled = Task {
        try await updates.download(large, to: directory.appendingPathComponent("cancelled.dmg")) { percent in
            if percent < 100 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        try await cancelled.value
        check(false, "Cancellation stops a partially downloaded update")
    } catch is CancellationError {
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(files == ["valid.dmg"], "Cancellation removes the partially downloaded update")
    }

    for (repository, message) in [
        ("bad-digest", "安装包校验失败，请重新下载。"),
        ("wrong-size", "安装包大小与 GitHub 发布记录不符。"),
        ("untrusted-response", "无法从 GitHub 下载安装包。")
    ] {
        let package = try await fixturePackage(updates, repository: repository, architecture: "arm64")
        let destination = directory.appendingPathComponent("\(repository).dmg")
        do {
            try await updates.download(package, to: destination)
            check(false, "Invalid downloads do not leave installer files (\(repository))")
        } catch {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            check(files == ["valid.dmg"] && error.localizedDescription == message,
                  "Invalid downloads do not leave installer files (\(repository))")
        }
    }
}

private let fixtureDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let cancellationBody = Data(repeating: 42, count: 256 * 1024)

private actor UpdateProgressLog {
    private(set) var values: [Int] = []
    func append(_ percent: Int) { values.append(percent) }
}

private func fixturePackage(_ updates: AppUpdateClient, repository: String, architecture: String) async throws -> AppUpdatePackage {
    let result = try await updates.check(repository: "fixture/\(repository)", installedVersion: "0.9.9", architecture: architecture)
    guard case .available(_, _, let package?) = result else {
        throw CoreError.message("Missing package for \(repository) \(architecture)")
    }
    return package
}

private final class UpdateFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", request.httpBody == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil, request.value(forHTTPHeaderField: "Cookie") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.host == "github.com" {
            let responseURL = url.path.hasPrefix("/fixture/untrusted-response/") ? URL(string: "https://example.invalid/file.dmg")! : url
            let body = url.path.hasPrefix("/fixture/cancellation/") ? cancellationBody : Data("abc".utf8)
            respond(at: responseURL, status: 200, body: body)
            return
        }
        guard url.host == "api.github.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let status: Int
        let json: String
        switch url.path {
        case "/repos/fixture/newer/releases/latest":
            status = 200
            json = #"{"tag_name":"v0.10.0","draft":false,"prerelease":false,"html_url":"https://example.invalid/untrusted"}"#
        case "/repos/fixture/preview/releases/latest":
            status = 200
            json = #"{"tag_name":"v2.0.0","draft":false,"prerelease":true}"#
        case "/repos/fixture/bad-tag/releases/latest":
            status = 200
            json = #"{"tag_name":"dev","draft":false,"prerelease":false}"#
        case "/repos/fixture/empty":
            status = 200
            json = #"{"private":false}"#
        case "/repos/fixture/offline/releases/latest":
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        default:
            let repository = url.path.split(separator: "/").dropFirst(2).first.map(String.init) ?? ""
            if let assets = Self.assets(for: repository) {
                status = 200
                json = #"{"tag_name":"v0.10.0","draft":false,"prerelease":false,"assets":\#(assets)}"#
            } else {
                status = 404
                json = #"{"message":"Not Found"}"#
            }
        }
        respond(at: url, status: status, body: Data(json.utf8))
    }

    private func respond(at url: URL, status: Int, body: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func assets(for repository: String) -> String? {
        let asset: (String, String, Int, String) -> String = { architecture, state, size, digest in
            #"{"name":"Inktray-0.10.0-macOS-\#(architecture).dmg","state":"\#(state)","size":\#(size),"digest":"sha256:\#(digest)","browser_download_url":"https://example.invalid/unsafe.dmg"}"#
        }
        let apple = asset("arm64", "uploaded", 3, fixtureDigest)
        switch repository {
        case "cancellation":
            let digest = SHA256.hash(data: cancellationBody).map { String(format: "%02x", $0) }.joined()
            return "[\(asset("arm64", "uploaded", cancellationBody.count, digest))]"
        case "packages": return "[\(apple),\(asset("x86_64", "uploaded", 3, fixtureDigest))]"
        case "duplicate": return "[\(apple),\(apple)]"
        case "malformed": return "{}"
        case "too-large": return "[\(asset("arm64", "uploaded", 256 * 1024 * 1024, fixtureDigest))]"
        case "not-uploaded": return "[\(asset("arm64", "starter", 3, fixtureDigest))]"
        case "bad-digest": return "[\(asset("arm64", "uploaded", 3, String(repeating: "a", count: 64)))]"
        case "wrong-size": return "[\(asset("arm64", "uploaded", 2, fixtureDigest))]"
        case "untrusted-response": return "[\(apple)]"
        default: return nil
        }
    }
}
