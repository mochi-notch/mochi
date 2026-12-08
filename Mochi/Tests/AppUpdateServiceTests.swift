import XCTest
@testable import Mochi

final class AppUpdateServiceTests: XCTestCase {
    func testInstalledVersionPreservesBetaName() {
        let info: [String: Any] = ["CFBundleShortVersionString": "1.4.0", "MochiReleaseTag": "v1.4.0-beta.2"]
        XCTAssertEqual(AppVersion.display(in: info), "1.4.0-beta.2")
        XCTAssertNil(AppVersion.releaseTag(in: ["CFBundleShortVersionString": "1.3.0", "MochiReleaseTag": "v1.4.0-beta.2"]))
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

    func testReleaseOrderingAndChannels() throws {
        func release(_ tag: String, beta: Bool = false, draft: Bool = false) throws -> MochiRelease {
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "prerelease": beta, "draft": draft,
                "html_url": "https://github.com/mktaher/mochi/releases", "assets": []
            ])
            return try JSONDecoder().decode(MochiRelease.self, from: json)
        }
        let releases = try [release("v1.9.0"), release("v1.10.0-beta.2", beta: true),
                            release("v1.10.0-beta.10", beta: true), release("v2.0.0", draft: true)]
        XCTAssertEqual(MochiRelease.newest(releases, includeBeta: false)?.tag_name, "v1.9.0")
        XCTAssertEqual(MochiRelease.newest(releases, includeBeta: true)?.tag_name, "v1.10.0-beta.10")
        XCTAssertTrue(MochiRelease.version("v1.10.0-beta.10")!.lexicographicallyPrecedes(MochiRelease.version("v1.10.0")!))
    }

    func testAssetSelectionNeverUsesWrongArchitecture() throws {
        let data = Data(#"{"tag_name":"v1.1.0","prerelease":false,"draft":false,"html_url":"https://github.com/mktaher/mochi/releases","assets":[{"name":"Mochi-v1.1.0-arm64.zip","browser_download_url":"https://github.com/mktaher/mochi/releases/download/v1.1.0/Mochi-v1.1.0-arm64.zip"}]}"#.utf8)
        let release = try JSONDecoder().decode(MochiRelease.self, from: data)
        XCTAssertNotNil(release.archive(architecture: "arm64"))
        XCTAssertNil(release.archive(architecture: "x86_64"))
    }
}
