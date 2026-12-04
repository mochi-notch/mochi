import XCTest
@testable import Mochi

final class OnboardingStateTests: XCTestCase {
    func testNewInstallResumesUntilFinished() {
        let name = "mochi-setup-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.register(defaults: ["registeredDefault": true])
        XCTAssertEqual(OnboardingState.prepare(defaults: defaults, bundleIdentifier: name), .firstInstall)
        defaults.set(false, forKey: "spotifyIntegrationEnabled")
        XCTAssertEqual(OnboardingState.prepare(defaults: defaults, bundleIdentifier: name), .resume)
        defaults.set(true, forKey: OnboardingState.completedKey)
        XCTAssertEqual(OnboardingState.prepare(defaults: defaults, bundleIdentifier: name), .completed)
    }

    func testExistingInstallKeepsPreferencesAndDoesNotInterruptLaunch() {
        let name = "mochi-setup-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "replaceVolumeHUD")
        defaults.set("twoMinutes", forKey: "sleepRetirement")
        XCTAssertEqual(OnboardingState.prepare(defaults: defaults, bundleIdentifier: name), .existingInstall)
        XCTAssertTrue(defaults.bool(forKey: "replaceVolumeHUD"))
        XCTAssertEqual(defaults.string(forKey: "sleepRetirement"), "twoMinutes")
        XCTAssertEqual(OnboardingState.prepare(defaults: defaults, bundleIdentifier: name), .completed)
    }
}
