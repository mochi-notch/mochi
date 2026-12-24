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

    // MARK: - Publisher

    func testUpdateMustComeFromMochisPublisherWhateverSignedTheInstalledApp() throws {
        let folder = try makeFolder()
        let installed = try makeSignedApp(in: folder, named: "Installed.app")
        let update = try makeSignedApp(in: folder, named: "Update.app")

        XCTAssertThrowsError(try AppInstaller.validate(update, current: installed, expectedVersion: "9.9.9")) { error in
            XCTAssertTrue(error.localizedDescription.contains("publisher"), error.localizedDescription)
        }
        XCTAssertNoThrow(try AppInstaller.validate(
            update, current: installed, expectedVersion: "9.9.9", publisher: #"identifier "com.mktaher.mochi""#
        ), "only the publisher is wrong with it")
    }

    func testRollbackStillAcceptsAnUnsignedPublishersEarlierCopy() throws {
        let folder = try makeFolder()
        let installed = try makeSignedApp(in: folder, named: "Installed.app")
        let earlier = try makeSignedApp(in: folder, named: "Earlier.app")

        XCTAssertNoThrow(try AppInstaller.validate(earlier, current: installed))
    }

    /// Many Macs don't have them, and the ones that do have different versions.
    func testChecksWorkOnAMacWithoutDeveloperTools() throws {
        let folder = try makeFolder()
        let installed = try makeSignedApp(in: folder, named: "Installed.app")
        let update = try makeSignedApp(in: folder, named: "Update.app")
        let original = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        setenv("DEVELOPER_DIR", "/nonexistent", 1)
        defer { if let original { setenv("DEVELOPER_DIR", original, 1) } else { unsetenv("DEVELOPER_DIR") } }

        XCTAssertNoThrow(try AppInstaller.validate(
            update, current: installed, expectedVersion: "9.9.9", publisher: #"identifier "com.mktaher.mochi""#
        ))
    }

    func testAnAppForAnotherProcessorIsRefused() throws {
        let folder = try makeFolder()
        let installed = try makeSignedApp(in: folder, named: "Installed.app")
        let other = try makeSignedApp(in: folder, named: "Other.app")
        // The start of a 64-bit PowerPC program: magic number, processor, variant, kind, then no load commands.
        let header: [UInt32] = [0xFEED_FACF, 0x0100_0012, 0, 2, 0, 0, 0, 0]
        try header.withUnsafeBytes { Data($0) }.write(to: other.appendingPathComponent("Contents/MacOS/Mochi"))

        XCTAssertThrowsError(try AppInstaller.validate(other, current: installed)) { error in
            XCTAssertTrue(error.localizedDescription.contains("processor"), error.localizedDescription)
        }
    }

    func testPublisherRequirementNamesTheReleaseTeam() {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(AppInstaller.publisherRequirement as CFString, [], &requirement), errSecSuccess)
        XCTAssertTrue(AppInstaller.publisherRequirement.contains(#"certificate leaf[subject.OU] = "AT5J462NBF""#))
        XCTAssertTrue(AppInstaller.publisherRequirement.contains("anchor apple generic"))
    }

    // MARK: - Clean-up

    func testCleanUpRemovesOnlyWhatUpdatesLeftBehind() throws {
        let fm = FileManager.default
        let folder = try makeFolder()
        let applications = folder.appendingPathComponent("Applications")
        let updates = folder.appendingPathComponent("Updates")
        let rollback = ".Mochi-rollback-\(UUID().uuidString).app"
        let leftovers = [".Mochi-\(UUID().uuidString).app", ".Mochi-rollback-\(UUID().uuidString).app", ".Mochi-\(UUID().uuidString).app.failed.app"]
        let kept = ["Mochi.app", ".Mochi-notes.app", ".Mochi-\(UUID().uuidString.lowercased()).app", ".Mochi-\(UUID().uuidString)", rollback]
        for name in leftovers + kept {
            try fm.createDirectory(at: applications.appendingPathComponent(name + "/Contents"), withIntermediateDirectories: true)
        }
        let precious = folder.appendingPathComponent("precious")
        try fm.createDirectory(at: precious, withIntermediateDirectories: true)
        let link = ".Mochi-\(UUID().uuidString).app"
        try fm.createSymbolicLink(at: applications.appendingPathComponent(link), withDestinationURL: precious)
        try fm.createDirectory(at: updates.appendingPathComponent(UUID().uuidString + "/Unpacked"), withIntermediateDirectories: true)
        try fm.createDirectory(at: updates.appendingPathComponent("mine"), withIntermediateDirectories: true)
        try Data("done".utf8).write(to: updates.appendingPathComponent("result.txt"))

        AppInstaller.cleanUp(applications: applications, updates: updates, keeping: applications.appendingPathComponent(rollback))

        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: applications.path)), Set(kept + [link]))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: updates.path)), ["mine", "result.txt"])
        XCTAssertTrue(fm.fileExists(atPath: precious.path))
    }

    func testCleanUpKeepsAnUpdateInProgressAndTheOnlyCopyToGoBackTo() throws {
        let fm = FileManager.default
        let applications = try makeFolder()
        let updates = try makeFolder()
        let stage = ".Mochi-\(UUID().uuidString).app"
        let rollback = ".Mochi-rollback-\(UUID().uuidString).app"
        let download = UUID().uuidString
        for folder in [applications.appendingPathComponent(stage), applications.appendingPathComponent(rollback), updates.appendingPathComponent(download)] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            // A staged app is a copy, and copies keep the original's creation date.
            try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: folder.path)
        }
        let missing = applications.appendingPathComponent(".Mochi-rollback-\(UUID().uuidString).app")

        AppInstaller.cleanUp(applications: applications, updates: updates, keeping: missing, addedBefore: Date().addingTimeInterval(-60))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: applications.path)), [stage, rollback])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: updates.path), [download])

        AppInstaller.cleanUp(applications: applications, updates: updates, keeping: missing)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: applications.path), [rollback], "nothing else is there to go back to")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: updates.path), [])
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A minimal Mochi with no certificate behind its signature.
    private func makeSignedApp(in folder: URL, named name: String) throws -> URL {
        let app = folder.appendingPathComponent(name)
        let programs = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: XCTUnwrap(Bundle.main.executableURL), to: programs.appendingPathComponent("Mochi"))
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.mktaher.mochi", "CFBundleExecutable": "Mochi", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "9.9.9", "MochiUpdateProtocolVersion": 1,
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(runProcess(executable: "/usr/bin/codesign", arguments: ["--force", "--sign", "-", app.path], timeout: 30)?.status, 0)
        return app
    }
}
