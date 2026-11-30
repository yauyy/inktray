import Foundation
import InktrayCore

func runAppUpdateChecks() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [UpdateFixture.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let updates = AppUpdateClient(session: session)

    let newer = try await updates.check(repository: "fixture/newer", installedVersion: "0.9.9")
    let page = URL(string: "https://github.com/fixture/newer/releases/tag/v0.10.0")!
    check(newer == .available(version: "0.10.0", page: page), "Numeric update comparison and trusted release page")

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
}

private final class UpdateFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.github.com", request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Authorization") == nil, request.httpBody == nil else {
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
            status = 404
            json = #"{"message":"Not Found"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
