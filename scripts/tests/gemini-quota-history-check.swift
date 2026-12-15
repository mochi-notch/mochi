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
        record(0, 180, reset: "moving")
        precondition(history.samples.count == 2, "Moving idle estimates should not fill history")
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let readings = (0..<4032).map { i in
            GeminiQuotaSample(bucket: "gemini-5h", date: start.addingTimeInterval(Double(i * 120)),
                              used: i == 17 ? 99 : 0, reset: "estimate-\(i)")
        }
        let series = GeminiQuotaSeries(readings)
        precondition(series.points.count <= 340, "Bound seven days of plotted points")
        precondition(series.points.contains { $0.sample.used == 99 }, "Keep brief peaks")
        precondition(series.points.last?.sample == readings.last)
        precondition(series.points.last?.segment == 2, "Idle estimates should not split the plot")
        precondition(series.nearest(to: readings[123].date.addingTimeInterval(10)) == readings[123])
        precondition(series.nearest(to: .distantPast) == readings.first)
        precondition(series.nearest(to: .distantFuture) == readings.last)
        precondition(GeminiQuotaSeries([]).nearest(to: start) == nil)
        let gap = GeminiQuotaSeries([readings[0], readings[35]])
        precondition(gap.points.map(\.segment) == [0, 1], "Don't connect offline gaps")
        print("Dense chart, rolling estimates, gaps, peak preservation and exact hover checks passed.")
        print("Gemini history checks passed: persistence, sampling, reset boundaries, retention and invalid/out-of-order input.")
    }
}
