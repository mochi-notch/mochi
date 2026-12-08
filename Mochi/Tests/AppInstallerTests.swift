import XCTest
@testable import Mochi

final class AppInstallerTests: XCTestCase {
    func testRenamedAppsAreAllowedOnlyInsideApplications() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        XCTAssertTrue(AppInstaller.isApplicationDestination(URL(fileURLWithPath: "/Applications/Mochi 2.app"), home: home))
        XCTAssertTrue(AppInstaller.isApplicationDestination(home.appendingPathComponent("Applications/Mochi Beta.app"), home: home))
        XCTAssertFalse(AppInstaller.isApplicationDestination(home.appendingPathComponent("Downloads/Mochi.app"), home: home))
        XCTAssertFalse(AppInstaller.isApplicationDestination(URL(fileURLWithPath: "/Applications/Nested/Mochi.app"), home: home))
    }
    func testInstallerRejectsNonApplicationsDestinationBeforeWriting() {
        XCTAssertThrowsError(try AppInstaller.prepare(archive: nil, rollback: nil,
            current: URL(fileURLWithPath: "/tmp/NotMochi.app"), expectedVersion: nil))
    }

    func testInstallerRejectsMissingBundle() {
        XCTAssertThrowsError(try AppInstaller.validate(URL(fileURLWithPath: "/tmp/missing-mochi-\(UUID()).app"),
            current: Bundle.main.bundleURL, expectedVersion: "99.0.0"))
    }
}
