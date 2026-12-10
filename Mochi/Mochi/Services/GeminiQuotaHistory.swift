import Foundation

nonisolated struct GeminiQuotaSample: Codable, Equatable, Identifiable, Sendable {
    let bucket: String
    let date: Date
    let used: Double
    let reset: String?
    var id: String { "\(bucket)/\(date.timeIntervalSince1970)" }
}

/// Quota observations, not token totals or billable spend. Never interpolates missing history.
@MainActor final class GeminiQuotaHistory {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    private let defaults: UserDefaults
    private let key = "geminiQuotaHistory.v1"
    private(set) var samples: [GeminiQuotaSample]

    init(defaults: UserDefaults = .standard, now: Date = .now) {
        self.defaults = defaults
        let decoded = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([GeminiQuotaSample].self, from: $0) } ?? []
        samples = Self.validSamples(decoded, now: now)
    }

    func record(periods: [String: QuotaPeriod], at date: Date, now: Date) {
        guard date <= now.addingTimeInterval(60), date >= now.addingTimeInterval(-300) else { return }
        var updated = Self.validSamples(samples, now: now)
        for (id, period) in periods.sorted(by: { $0.key < $1.key }) where id.hasPrefix("gemini") {
            guard period.utilization.isFinite, (0...100).contains(period.utilization) else { continue }
            if let last = updated.last(where: { $0.bucket == id }) {
                guard date > last.date else { continue }
                if date.timeIntervalSince(last.date) < 300, last.reset == period.resetsAt,
                   abs(last.used - period.utilization) < 1 { continue }
            }
            updated.append(GeminiQuotaSample(bucket: id, date: date, used: period.utilization, reset: period.resetsAt))
        }
        let retained = Array(updated.sorted { $0.date < $1.date }.suffix(4032))
        guard retained != samples else { return }
        samples = retained
        if let data = try? JSONEncoder().encode(samples) { defaults.set(data, forKey: key) }
    }

    private static func validSamples(_ samples: [GeminiQuotaSample], now: Date) -> [GeminiQuotaSample] {
        Array(samples.filter {
            $0.date >= now.addingTimeInterval(-7 * 86400) && $0.date <= now.addingTimeInterval(60)
                && $0.used.isFinite && (0...100).contains($0.used) && $0.bucket.hasPrefix("gemini")
        }.sorted { $0.date < $1.date }.suffix(4032))
    }
}
