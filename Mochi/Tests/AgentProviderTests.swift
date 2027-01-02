import XCTest
@testable import Mochi

@MainActor
final class AgentProviderTests: XCTestCase {
    func testStoredNamesRoundTrip() throws {
        for provider in AgentProvider.allCases + [.grok, .t3(driver: "newAgent")] {
            XCTAssertEqual(AgentProvider(rawValue: provider.rawValue), provider)
            XCTAssertEqual(try JSONDecoder().decode(AgentProvider.self, from: JSONEncoder().encode(provider)), provider)
            let key = ProviderSessionKey(provider: provider, rawSessionId: "t3:remote:env-1:chat")
            XCTAssertEqual(ProviderSessionKey(stableId: key.stableId), key)
        }
        for rawValue in ["", "t3-", "t3-a:b", "cursor"] {
            XCTAssertNil(AgentProvider(rawValue: rawValue), rawValue)
        }
    }

    func testTheLastUsedProviderIsRemembered() {
        let previous = AppSettings.lastUsedAgentProvider
        defer { AppSettings.lastUsedAgentProvider = previous }
        AppSettings.lastUsedAgentProvider = .grok
        XCTAssertEqual(AppSettings.lastUsedAgentProvider, .grok)
    }

    func testAProviderSwitchedOffInSettingsIsNotShown() {
        let defaults = UserDefaults.standard
        let hooksKey = "agentHooksDisabledProviders"
        let previous = [T3UsageStore.hiddenDriversKey, hooksKey].map { ($0, defaults.object(forKey: $0)) }
        defer { previous.forEach { defaults.set($1, forKey: $0) } }

        defaults.set(["opencode"], forKey: T3UsageStore.hiddenDriversKey)
        defaults.removeObject(forKey: hooksKey)
        XCTAssertTrue(ProviderVisibility.isShown(.grok))
        XCTAssertFalse(ProviderVisibility.isShown(.t3(driver: "opencode")))

        AppSettings.setHooksEnabled(false, for: .grok)
        XCTAssertTrue(AppSettings.areHooksEnabled(for: .grok))
        XCTAssertNil(defaults.object(forKey: hooksKey))
    }
}
