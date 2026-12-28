import Foundation

nonisolated enum CostProvider: String, Codable, Sendable, CaseIterable {
    case claude
    case codex
    case gemini
}

private extension Int {
    /// Stops at the largest number instead of crashing, whatever a damaged file adds up to.
    nonisolated static func capped(_ l: Int, _ r: Int) -> Int {
        let (sum, overflow) = l.addingReportingOverflow(r)
        return overflow ? (r < 0 ? .min : .max) : sum
    }

    nonisolated static func excess(_ l: Int, over r: Int) -> Int {
        let (difference, overflow) = l.subtractingReportingOverflow(r)
        return overflow ? 0 : Swift.max(0, difference)
    }
}

nonisolated struct ModelTokenTotals: Equatable, Sendable, Codable {
    var input: Int = 0
    var cacheRead: Int = 0
    var cacheCreation: Int = 0
    var cacheCreation1h: Int = 0
    var output: Int = 0
    var costNanos: Int = 0
    var requestCount: Int = 0
    var pricedCount: Int = 0

    var totalTokens: Int { [cacheRead, cacheCreation, output].reduce(input, Int.capped) }
    var costUSD: Double { Double(costNanos) / 1_000_000_000 }

    static func + (l: ModelTokenTotals, r: ModelTokenTotals) -> ModelTokenTotals {
        ModelTokenTotals(
            input: .capped(l.input, r.input), cacheRead: .capped(l.cacheRead, r.cacheRead),
            cacheCreation: .capped(l.cacheCreation, r.cacheCreation),
            cacheCreation1h: .capped(l.cacheCreation1h, r.cacheCreation1h),
            output: .capped(l.output, r.output), costNanos: .capped(l.costNanos, r.costNanos),
            requestCount: .capped(l.requestCount, r.requestCount), pricedCount: .capped(l.pricedCount, r.pricedCount))
    }

    /// How much of each number goes beyond `other`'s, never below zero.
    func excess(over other: ModelTokenTotals) -> ModelTokenTotals {
        ModelTokenTotals(
            input: .excess(input, over: other.input), cacheRead: .excess(cacheRead, over: other.cacheRead),
            cacheCreation: .excess(cacheCreation, over: other.cacheCreation),
            cacheCreation1h: .excess(cacheCreation1h, over: other.cacheCreation1h),
            output: .excess(output, over: other.output), costNanos: .excess(costNanos, over: other.costNanos),
            requestCount: .excess(requestCount, over: other.requestCount),
            pricedCount: .excess(pricedCount, over: other.pricedCount))
    }

    static func += (l: inout ModelTokenTotals, r: ModelTokenTotals) {
        l = l + r
    }
}

typealias DayModelBuckets = [String: [String: ModelTokenTotals]]

nonisolated struct DailyCostReport: Equatable, Sendable {
    nonisolated struct Segment: Equatable, Sendable, Identifiable {
        let rank: Int
        let costUSD: Double
        let models: [String]
        var id: Int { rank }
    }

    nonisolated struct DayEntry: Equatable, Sendable, Identifiable {
        let day: String
        let date: Date
        let costUSD: Double
        let totalTokens: Int
        let requestCount: Int
        let pricedFraction: Double
        let topModel: String?
        let segments: [Segment]
        var id: String { day }
    }

    static let shadedModelCount = 2

    let provider: CostProvider
    let entries: [DayEntry]
    let topModel: String?
    let shadedModels: [String]

    /// False when every reply falls outside the report's days.
    var hasRequests: Bool { entries.contains { $0.requestCount > 0 } }
    var windowCostUSD: Double { entries.reduce(0) { $0 + $1.costUSD } }
    var windowTokens: Int { entries.reduce(0) { .capped($0, $1.totalTokens) } }
    var todayCostUSD: Double { entries.last?.costUSD ?? 0 }
    var todayTokens: Int { entries.last?.totalTokens ?? 0 }

    /// The spend on `date`'s day; 0 when the report was made on an earlier day and hasn't caught up yet.
    func costUSD(on date: Date, calendar: Calendar) -> Double {
        let key = Self.dayKey(date, calendar: calendar)
        return entries.last { $0.day == key }?.costUSD ?? 0
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func make(
        provider: CostProvider, buckets: DayModelBuckets,
        windowStart: Date, today: Date, calendar: Calendar,
        shadedModelCount: Int = shadedModelCount) -> DailyCostReport
    {
        var days: [(key: String, date: Date, models: [String: ModelTokenTotals])] = []
        var cursor = calendar.startOfDay(for: windowStart)
        let last = calendar.startOfDay(for: today)
        var windowTotalsByModel: [String: ModelTokenTotals] = [:]
        while cursor <= last {
            let key = dayKey(cursor, calendar: calendar)
            let models = buckets[key] ?? [:]
            for (m, t) in models {
                windowTotalsByModel[m, default: ModelTokenTotals()] += t
            }
            days.append((key, cursor, models))
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        let shadedModels = Array(rankedModels(in: windowTotalsByModel).prefix(shadedModelCount))
        let entries = days.map { day -> DayEntry in
            var totals = ModelTokenTotals()
            for t in day.models.values { totals += t }
            let priced = totals.requestCount == 0 ? 1 : Double(totals.pricedCount) / Double(totals.requestCount)
            return DayEntry(
                day: day.key, date: day.date, costUSD: totals.costUSD,
                totalTokens: totals.totalTokens, requestCount: totals.requestCount,
                pricedFraction: priced, topModel: topModel(in: day.models),
                segments: segments(for: day.models, shadedModels: shadedModels))
        }
        return DailyCostReport(
            provider: provider, entries: entries,
            topModel: shadedModels.first, shadedModels: shadedModels)
    }

    static func segments(
        for models: [String: ModelTokenTotals], shadedModels: [String]) -> [Segment]
    {
        var result: [Segment] = []
        for (rank, model) in shadedModels.enumerated() {
            if let cost = models[model]?.costUSD, cost > 0 {
                result.append(Segment(rank: rank, costUSD: cost, models: [model]))
            }
        }
        let others = models.filter { !shadedModels.contains($0.key) && $0.value.costUSD > 0 }
        if !others.isEmpty {
            let names = others
                .sorted { lhs, rhs in
                    lhs.value.costUSD != rhs.value.costUSD
                        ? lhs.value.costUSD > rhs.value.costUSD
                        : lhs.key < rhs.key
                }
                .map(\.key)
            result.append(Segment(
                rank: shadedModels.count,
                costUSD: others.values.reduce(0) { $0 + $1.costUSD },
                models: names))
        }
        return result
    }

    static func combinedAcrossProviders(
        _ perProvider: [(provider: CostProvider, buckets: DayModelBuckets)],
        windowStart: Date, today: Date, calendar: Calendar) -> DailyCostReport
    {
        combined(
            CostProvider.allCases.compactMap { provider in
                perProvider.first { $0.provider == provider }.map { (provider.rawValue, $0.buckets) }
            },
            provider: perProvider.first?.provider ?? .claude,
            windowStart: windowStart, today: today, calendar: calendar)
    }

    /// One bar segment per series (a provider, a Claude account, …), stacked in the given order;
    /// each segment's `models` holds just its series key.
    static func combined(
        _ series: [(key: String, buckets: DayModelBuckets)], provider: CostProvider,
        windowStart: Date, today: Date, calendar: Calendar) -> DailyCostReport
    {
        var seriesBuckets: DayModelBuckets = [:]
        var modelBuckets: DayModelBuckets = [:]
        for (key, buckets) in series {
            for (day, models) in buckets {
                for (model, totals) in models {
                    seriesBuckets[day, default: [:]][key, default: ModelTokenTotals()] += totals
                    modelBuckets[day, default: [:]][model, default: ModelTokenTotals()] += totals
                }
            }
        }
        let base = make(
            provider: provider, buckets: seriesBuckets,
            windowStart: windowStart, today: today, calendar: calendar,
            shadedModelCount: series.count)
        let order = Dictionary(series.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var windowTotalsByModel: [String: ModelTokenTotals] = [:]
        for entry in base.entries {
            for (model, totals) in modelBuckets[entry.day] ?? [:] {
                windowTotalsByModel[model, default: ModelTokenTotals()] += totals
            }
        }
        let entries = base.entries.map { e in
            DayEntry(
                day: e.day, date: e.date, costUSD: e.costUSD,
                totalTokens: e.totalTokens, requestCount: e.requestCount,
                pricedFraction: e.pricedFraction,
                topModel: topModel(in: modelBuckets[e.day] ?? [:]),
                segments: e.segments.sorted { seriesOrder($0, order) < seriesOrder($1, order) })
        }
        return DailyCostReport(
            provider: base.provider, entries: entries,
            topModel: topModel(in: windowTotalsByModel),
            shadedModels: base.shadedModels)
    }

    private static func seriesOrder(_ segment: Segment, _ order: [String: Int]) -> Int {
        segment.models.first.flatMap { order[$0] } ?? order.count
    }

    /// Adds up several sources' buckets, e.g. every Claude account's.
    static func merged(_ sources: [DayModelBuckets]) -> DayModelBuckets {
        var result: DayModelBuckets = [:]
        for buckets in sources {
            for (day, models) in buckets {
                for (model, totals) in models {
                    result[day, default: [:]][model, default: ModelTokenTotals()] += totals
                }
            }
        }
        return result
    }

    /// The part of `buckets` that `sources` don't account for.
    static func remainder(of buckets: DayModelBuckets, minus sources: [DayModelBuckets]) -> DayModelBuckets {
        let accounted = merged(sources)
        return buckets.reduce(into: [:]) { result, day in
            for (model, totals) in day.value {
                let rest = totals.excess(over: accounted[day.key]?[model] ?? ModelTokenTotals())
                if rest != ModelTokenTotals() { result[day.key, default: [:]][model] = rest }
            }
        }
    }

    static func rankedModels(in totalsByModel: [String: ModelTokenTotals]) -> [String] {
        totalsByModel
            .sorted { lhs, rhs in
                if lhs.value.costNanos != rhs.value.costNanos {
                    return lhs.value.costNanos > rhs.value.costNanos
                }
                if lhs.value.totalTokens != rhs.value.totalTokens {
                    return lhs.value.totalTokens > rhs.value.totalTokens
                }
                return lhs.key < rhs.key
            }
            .map(\.key)
    }

    static func topModel(in totalsByModel: [String: ModelTokenTotals]) -> String? {
        rankedModels(in: totalsByModel).first
    }
}
