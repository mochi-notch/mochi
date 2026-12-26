import XCTest
@testable import Mochi

final class GeminiModelPricingTests: XCTestCase {
    func testNormalizeGeminiModelStripsPrefixAndSuffixesAndAliasesHelium() {
        XCTAssertEqual(CostPricing.normalizeGeminiModel("google/gemini-3.8-flash-tiered"), "gemini-3.8-flash")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("models/gemini-4-hydrogen-low"), "gemini-4-hydrogen")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-4-neon-medium"), "gemini-4-neon")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-4-carbon-high"), "gemini-4-carbon")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-4-argon-xhigh"), "gemini-4-argon")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-3.7-flash-exp"), "gemini-3.7-flash")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-3.7-flash-exp-a"), "gemini-3.7-flash")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-4-helium"), "gemini-helium")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("google/gemini-4-helium-tiered"), "gemini-helium")
        XCTAssertEqual(CostPricing.normalizeGeminiModel("gemini-4-helium-high"), "gemini-helium")
    }

    func testFallbackCatalogPricesAllKnownGeminiModelsAndLeavesUnlistedUnpriced() {
        let catalog = PricingCatalog(config: .gemini, fallbackBundle: .main)

        func assertRates(_ model: String, input: Double, output: Double, cacheRead: Double, line: UInt = #line) {
            guard let p = catalog.pricing(model: model) else {
                XCTFail("Missing fallback price for \(model)", line: line)
                return
            }
            XCTAssertEqual(p.inputPerToken, input / 1_000_000, accuracy: 1e-15, line: line)
            XCTAssertEqual(p.outputPerToken, output / 1_000_000, accuracy: 1e-15, line: line)
            XCTAssertEqual(p.cacheReadPerToken, cacheRead / 1_000_000, accuracy: 1e-15, line: line)
            XCTAssertEqual(p.cacheCreationPerToken, 0, accuracy: 1e-15, line: line)
        }

        assertRates("gemini-helium", input: 1.5, output: 7.5, cacheRead: 0.075)
        assertRates("gemini-4-helium", input: 1.5, output: 7.5, cacheRead: 0.075)
        assertRates("gemini-4-hydrogen", input: 1.5, output: 7.5, cacheRead: 0.075)
        assertRates("gemini-4-neon", input: 3.0, output: 15.0, cacheRead: 0.15)
        assertRates("gemini-4-carbon", input: 4.0, output: 20.0, cacheRead: 0.2)
        assertRates("gemini-4-argon", input: 4.0, output: 20.0, cacheRead: 0.2)
        assertRates("gemini-3.8-flash", input: 1.5, output: 7.5, cacheRead: 0.15)
        assertRates("gemini-3.7-flash", input: 1.5, output: 7.5, cacheRead: 0.15)

        // No prefix matching: unlisted variants remain unpriced.
        XCTAssertNil(catalog.pricing(model: "gemini-3.8-flash-custom"))
        XCTAssertNil(catalog.pricing(model: "gemini-99-unknown"))
    }

    func testProviderConfigGeminiMatchesSpec() {
        XCTAssertEqual(ProviderConfig.gemini.fallbackResource, "gemini-pricing-fallback")
        XCTAssertEqual(ProviderConfig.gemini.modelsDevKey, .google)
        XCTAssertEqual(ProviderConfig.gemini.plausibilityAnchors, ["gemini-3"])
        XCTAssertEqual(ProviderConfig.gemini.snapshotFileName, "models-dev-google.json")
        XCTAssertFalse(ProviderConfig.gemini.pricesUnlistedVariantsByPrefix)
    }

    func testProcessNetworkDataReadsGoogleSectionAndChecksGemini3Anchor() {
        let validJSON = """
        {
          "google": {
            "models": {
              "gemini-3.8-flash": {
                "cost": { "input": 2.0, "output": 10.0, "cache_read": 0.2, "cache_write": 0.0 }
              },
              "gemini-4-helium": {
                "cost": { "input": 1.25, "output": 6.25, "cache_read": 0.05 }
              }
            }
          }
        }
        """.data(using: .utf8)!

        let catalog = PricingCatalog(config: .gemini, fallbackBundle: .main)
        XCTAssertTrue(catalog.processNetworkData(validJSON))
        XCTAssertEqual(catalog.pricing(model: "gemini-3.8-flash")?.inputPerToken ?? 0, 2.0 / 1_000_000, accuracy: 1e-15)
        XCTAssertEqual(catalog.pricing(model: "gemini-helium")?.outputPerToken ?? 0, 6.25 / 1_000_000, accuracy: 1e-15)
        XCTAssertEqual(catalog.pricing(model: "gemini-helium")?.cacheCreationPerToken ?? -1, 0, accuracy: 1e-15)

        let missingAnchorJSON = """
        {
          "google": {
            "models": {
              "gemini-4-helium": {
                "cost": { "input": 99.0, "output": 99.0 }
              }
            }
          }
        }
        """.data(using: .utf8)!

        XCTAssertFalse(catalog.processNetworkData(missingAnchorJSON))
        // Previous valid price remains intact.
        XCTAssertEqual(catalog.pricing(model: "gemini-helium")?.outputPerToken ?? 0, 6.25 / 1_000_000, accuracy: 1e-15)
    }
}
