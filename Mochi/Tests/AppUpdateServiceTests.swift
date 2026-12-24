import XCTest
import CryptoKit
@testable import Mochi

final class AppUpdateServiceTests: XCTestCase {
    func testDisplayUsesNumericBundleVersion() {
        let info: [String: Any] = ["CFBundleShortVersionString": "1.6.0", "MochiReleaseTag": "v1.5.0-beta.8"]
        XCTAssertEqual(AppVersion.display(in: info), "1.6.0")
    }

    @MainActor
    func testInstallFailureRemainsVisibleUntilDismissed() async {
        let service = AppUpdateService()
        await service.install()
        XCTAssertEqual(service.installError, "Download the update before installing.")
        XCTAssertEqual(service.message, service.installError)
        XCTAssertFalse(service.busy)
        service.dismissInstallError()
        XCTAssertNil(service.installError)
    }

    func testOnlyPublishedNumericReleasesAreEligible() throws {
        func release(_ tag: String, beta: Bool = false, draft: Bool = false) throws -> MochiRelease {
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "prerelease": beta, "draft": draft,
                "html_url": "https://github.com/mochi-notch/mochi/releases", "assets": []
            ])
            return try JSONDecoder().decode(MochiRelease.self, from: json)
        }
        let releases = try [release("v1.9.0"), release("v1.10.0"), release("v1.11.0-beta.1"),
                            release("v2.0.0", draft: true), release("v3.0.0", beta: true)]
        XCTAssertEqual(MochiRelease.newest(releases)?.tag_name, "v1.10.0")
        XCTAssertNil(try MochiRelease.newest([release("v1.5.0-beta.8", beta: true)]))
        for invalid in ["v1.6", "v1.6.0-rc.1", "v1.6.0+16", "v01.6.0", "v1.6.0.0", "v1.-1.0"] {
            XCTAssertNil(MochiRelease.version(invalid))
        }
    }

    func testAssetSelectionNeverUsesWrongArchitecture() throws {
        let data = Data(#"{"tag_name":"v1.1.0","prerelease":false,"draft":false,"html_url":"https://github.com/mochi-notch/mochi/releases","assets":[{"name":"Mochi-v1.1.0-arm64.zip","browser_download_url":"https://github.com/mochi-notch/mochi/releases/download/v1.1.0/Mochi-v1.1.0-arm64.zip"}]}"#.utf8)
        let release = try JSONDecoder().decode(MochiRelease.self, from: data)
        XCTAssertNotNil(release.archive(architecture: "arm64"))
        XCTAssertNil(release.archive(architecture: "x86_64"))
    }

    @MainActor
    func testCheckUsesWebsiteFeedBeforeGitHub() async {
        let releasesJSON = Data("""
        [{
          "tag_name": "v1.8.0",
          "body": "Signed release",
          "prerelease": false,
          "draft": false,
          "html_url": "https://github.com/mochi-notch/mochi/releases/tag/v1.8.0",
          "assets": []
        }]
        """.utf8)
        var requestedHosts: [String] = []
        let service = AppUpdateService(
            currentVersion: "1.7.3",
            transport: .init(
                data: { request in
                    let host = request.url?.host ?? ""
                    requestedHosts.append(host)
                    let code = host == "trymochi.org" ? 200 : 500
                    let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
                    return (host == "trymochi.org" ? releasesJSON : Data(), response)
                },
                githubCLI: { _, _ in
                    XCTFail("gh fallback should not run when trymochi.org succeeds")
                    return nil
                }
            )
        )
        await service.check()
        XCTAssertEqual(service.release?.tag_name, "v1.8.0")
        XCTAssertEqual(requestedHosts, ["trymochi.org"])
    }

    @MainActor
    func testCheckAndDownloadFallBackToGitHubCLIOnRateLimit() async throws {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let archiveBytes = Data("mochi-zip".utf8)
        let archiveHash = SHA256.hash(data: archiveBytes).map { String(format: "%02x", $0) }.joined()
        let checksumBytes = Data("\(archiveHash)  Mochi-v1.8.0-\(architecture).zip\n".utf8)
        let releasesJSON = Data("""
        [{
          "tag_name": "v1.8.0",
          "body": "Signed release",
          "prerelease": false,
          "draft": false,
          "html_url": "https://github.com/mochi-notch/mochi/releases/tag/v1.8.0",
          "assets": [
            {
              "id": 101,
              "name": "Mochi-v1.8.0-\(architecture).zip",
              "browser_download_url": "https://github.com/mochi-notch/mochi/releases/download/v1.8.0/Mochi-v1.8.0-\(architecture).zip"
            },
            {
              "id": 102,
              "name": "Mochi-v1.8.0-\(architecture).zip.sha256",
              "browser_download_url": "https://github.com/mochi-notch/mochi/releases/download/v1.8.0/Mochi-v1.8.0-\(architecture).zip.sha256"
            }
          ]
        }]
        """.utf8)
        var cliCalls: [String] = []
        let updates = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-updates-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: updates) }

        for statusCode in [403, 429] {
            cliCalls.removeAll()
            let service = AppUpdateService(
                currentVersion: "1.7.3",
                transport: .init(
                    data: { request in
                        let code = request.url?.host == "trymochi.org" ? 404 : statusCode
                        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
                        return (Data(), response)
                    },
                    githubCLI: { endpoint, _ in
                        cliCalls.append(endpoint)
                        if endpoint == "repos/mochi-notch/mochi/releases?per_page=100" { return releasesJSON }
                        if endpoint == "repos/mochi-notch/mochi/releases/assets/102" { return checksumBytes }
                        if endpoint == "repos/mochi-notch/mochi/releases/assets/101" { return archiveBytes }
                        return nil
                    }
                ),
                updatesDirectory: updates
            )
            await service.check()
            XCTAssertEqual(service.release?.tag_name, "v1.8.0")
            XCTAssertTrue(service.isNewer)
            await service.download()
            let archive = try XCTUnwrap(service.downloadedArchive)
            addTeardownBlock { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
            // Beside the other update files, where the clean-up finds it, and never in Downloads.
            let folder = archive.deletingLastPathComponent()
            XCTAssertEqual(folder.deletingLastPathComponent().path, updates.path)
            XCTAssertNotNil(UUID(uuidString: folder.lastPathComponent))
            XCTAssertEqual(cliCalls, [
                "repos/mochi-notch/mochi/releases?per_page=100",
                "repos/mochi-notch/mochi/releases/assets/102",
                "repos/mochi-notch/mochi/releases/assets/101"
            ])
        }
    }

    @MainActor
    func testRateLimitWithoutGitHubCLIShowsHelpfulError() async {
        let service = AppUpdateService(
            currentVersion: "1.7.3",
            transport: .init(
                data: { request in
                    let code = request.url?.host == "trymochi.org" ? 503 : 403
                    let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
                    return (Data(), response)
                },
                githubCLI: { _, _ in nil }
            )
        )
        await service.check()
        XCTAssertNil(service.release)
        XCTAssertEqual(service.message, "GitHub is unavailable or rate limited. Sign in with gh auth login or try again later.")
    }
}
