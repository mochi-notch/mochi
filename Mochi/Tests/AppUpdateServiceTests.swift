import XCTest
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
}
