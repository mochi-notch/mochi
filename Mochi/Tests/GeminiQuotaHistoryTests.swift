import XCTest
@testable import Mochi

@MainActor final class GeminiQuotaHistoryTests: XCTestCase {
    func testSamplesPersistWithoutInventingPastUsageAndKeepResets() throws {
        let name = "GeminiQuotaHistoryTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let now = Date()
        let history = GeminiQuotaHistory(defaults: defaults, now: now)
        XCTAssertTrue(history.samples.isEmpty)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: 17, resetsAt: "first")], at: now, now: now)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: 17, resetsAt: "first")], at: now.addingTimeInterval(60), now: now.addingTimeInterval(60))
        XCTAssertEqual(history.samples.count, 1)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: 0, resetsAt: "second")], at: now.addingTimeInterval(120), now: now.addingTimeInterval(120))
        let loaded = GeminiQuotaHistory(defaults: defaults, now: now.addingTimeInterval(120))
        XCTAssertEqual(loaded.samples.map(\.used), [17, 0])
        XCTAssertTrue(GeminiQuotaHistory(defaults: defaults, now: now.addingTimeInterval(8 * 86400)).samples.isEmpty)
    }

    func testInvalidAndOutOfOrderSamplesAreIgnored() throws {
        let name = "GeminiQuotaHistoryTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let now = Date()
        let history = GeminiQuotaHistory(defaults: defaults, now: now)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: .nan, resetsAt: nil)], at: now, now: now)
        XCTAssertTrue(history.samples.isEmpty)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: 25, resetsAt: nil)], at: now, now: now)
        history.record(periods: ["gemini-5h": QuotaPeriod(utilization: 10, resetsAt: nil)], at: now.addingTimeInterval(-1), now: now)
        XCTAssertEqual(history.samples.map(\.used), [25])
    }
}
