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
                // AGY advances the projected reset on every idle poll.
                if date.timeIntervalSince(last.date) < 300,
                   last.reset == period.resetsAt || (last.used == 0 && period.utilization == 0),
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

/// Build once per history change. The compact seven-day plot has about two pixels per hour.
/// Keep each hour's extremes in time order and use the original readings for inspection.
nonisolated struct GeminiQuotaSeries: Sendable {
    struct Point: Identifiable, Sendable {
        let sample: GeminiQuotaSample
        let segment: Int
        var id: Date { sample.date }
        var needsDot = false
    }

    private let readings: [GeminiQuotaSample]
    let points: [Point]

    init(_ readings: [GeminiQuotaSample]) {
        self.readings = readings
        var result: [Point] = []
        var segment = 0
        var low = 0, high = 0
        var segments: [Int] = []
        var hour: Double?
        func append(_ index: Int) {
            guard result.last?.id != readings[index].date else { return }
            result.append(Point(sample: readings[index], segment: segments[index]))
        }
        func appendExtremes() {
            append(min(low, high))
            append(max(low, high))
        }
        for i in readings.indices {
            let sample = readings[i]
            if i > 0 {
                let previous = readings[i - 1]
                // A rolling reset estimate at zero is not a new quota window.
                if sample.date.timeIntervalSince(previous.date) > 600 ||
                    (sample.reset != previous.reset && (sample.used > 0 || previous.used > 0)) {
                    segment += 1
                }
            }
            segments.append(segment)
            let nextHour = floor(sample.date.timeIntervalSinceReferenceDate / 3600)
            if nextHour != hour {
                if hour != nil { appendExtremes() } else { append(i) }
                hour = nextHour
                low = i
                high = i
            } else {
                if sample.used < readings[low].used { low = i }
                if sample.used >= readings[high].used { high = i }
            }
        }
        if !readings.isEmpty {
            appendExtremes()
            append(readings.count - 1)
        }
        for i in result.indices {
            let ends = i == result.count - 1 || result[i + 1].segment != result[i].segment
            result[i].needsDot = ends
        }
        points = result
    }

    func nearest(to date: Date) -> GeminiQuotaSample? {
        guard !readings.isEmpty else { return nil }
        var lo = 0, hi = readings.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if readings[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return readings.first }
        if lo == readings.count { return readings.last }
        return date.timeIntervalSince(readings[lo-1].date) <= readings[lo].date.timeIntervalSince(date)
            ? readings[lo-1] : readings[lo]
    }
}
