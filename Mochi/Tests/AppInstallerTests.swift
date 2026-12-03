import XCTest
@testable import Mochi

final class AppInstallerTests: XCTestCase {
    func testInstallerRejectsNonApplicationsDestinationBeforeWriting() {
        XCTAssertThrowsError(try AppInstaller.prepare(archive: nil, rollback: nil,
            current: URL(fileURLWithPath: "/tmp/NotMochi.app"), expectedVersion: nil))
    }

    func testInstallerRejectsMissingBundle() {
        XCTAssertThrowsError(try AppInstaller.validate(URL(fileURLWithPath: "/tmp/missing-mochi-\(UUID()).app"),
            current: Bundle.main.bundleURL, expectedVersion: "99.0.0"))
    }
}
