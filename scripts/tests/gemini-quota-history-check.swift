import Foundation

@main @MainActor struct Check {
    static func main() {
        let name = "GeminiHistoryCheck.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let now = Date()
        let history = GeminiQuotaHistory(defaults: defaults, now: now)
        precondition(history.samples.isEmpty, "Never invent earlier usage")
        func record(_ used: Double, _ delta: Double, reset: String = "first") {
            history.record(periods: ["gemini-5h": QuotaPeriod(utilization: used, resetsAt: reset)],
                at: now.addingTimeInterval(delta), now: now.addingTimeInterval(max(0, delta)))
        }
        record(.nan, 0)
        precondition(history.samples.isEmpty, "Reject invalid percentages")
        record(17, 0)
        record(17, 60)
        precondition(history.samples.count == 1, "Coalesce unchanged observations")
        record(10, -1)
        precondition(history.samples.count == 1, "Reject older observations")
        record(0, 120, reset: "second")
        let loaded = GeminiQuotaHistory(defaults: defaults, now: now.addingTimeInterval(120))
        precondition(loaded.samples.map(\.used) == [17, 0], "Preserve reset boundaries across launches")
        precondition(GeminiQuotaHistory(defaults: defaults, now: now.addingTimeInterval(8 * 86400)).samples.isEmpty,
            "Expire observations beyond seven days")
        print("Gemini history checks passed: persistence, sampling, reset boundaries, retention and invalid/out-of-order input.")
    }
}
