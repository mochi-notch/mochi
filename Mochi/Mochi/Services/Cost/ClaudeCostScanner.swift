import Foundation

nonisolated final class ClaudeCostScanner {
    let projectsRoots: [URL]
    let pricing: any ClaudePricingProviding
    let windowDays: Int
    let calendar: Calendar

    nonisolated private static let assistantMarker = LogLineMarker(#""type":"assistant""#)
    nonisolated private static let usageMarker = LogLineMarker(#""usage""#)

    nonisolated init(projectsRoots: [URL], pricing: any ClaudePricingProviding, windowDays: Int, calendar: Calendar) {
        self.projectsRoots = projectsRoots
        self.pricing = pricing
        self.windowDays = windowDays
        self.calendar = calendar
    }

    nonisolated deinit {}

    nonisolated func scan(cache input: CostUsageCache, now: Date) -> CostUsageCache {
        var cache = input
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1),
                                        to: calendar.startOfDay(for: now))!
        let sinceKey = DailyCostReport.dayKey(windowStart, calendar: calendar)
        let cutoffDay = CostLogLine.cutoffDay(forWindowStart: windowStart, timeZone: calendar.timeZone)
        let logs = CostLogFiles.list(in: projectsRoots)
        var seen = Set<String>()
        var models = ModelPricingLookup(pricing: pricing, normalize: CostPricing.normalizeClaudeModel)
        cache.scanLogs(logs, windowStart: windowStart, sinceKey: sinceKey) { log, state, buckets in
            let startOffset = state.offset
            if startOffset > 0 { seen.formUnion(state.recentDedupKeys ?? []) }
            var dedupKeys: [String] = []
            let (offset, checkpoint) = try CostLogFiles.forEachLine(
                in: log, from: startOffset, matching: state.logCheckpoint
            ) { line in
                if let key = handleLine(line, sinceKey: sinceKey, cutoffDay: cutoffDay,
                                        seen: &seen, models: &models, into: &buckets) {
                    dedupKeys.append(key)
                }
            }
            state.offset = offset
            state.logCheckpoint = checkpoint
            state.recentDedupKeys = state.dedupKeys(afterReadingFrom: startOffset, adding: dedupKeys)
        } resetParser: {
            seen.removeAll()
        }
        return cache
    }

    nonisolated private func handleLine(_ line: UnsafeRawBufferPointer, sinceKey: String, cutoffDay: [UInt8],
                                        seen: inout Set<String>, models: inout ModelPricingLookup,
                                        into buckets: inout DayModelBuckets) -> String? {
        guard Self.assistantMarker.occurs(in: line),
              Self.usageMarker.occurs(in: line),
              !CostLogLine.isDated(line, before: cutoffDay) else { return nil }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              obj["type"] as? String == "assistant",
              let ts = obj["timestamp"] as? String,
              let date = CostLogLine.date(fromTimestamp: ts) else { return nil }
        let dayKey = DailyCostReport.dayKey(date, calendar: calendar)
        guard dayKey >= sinceKey else { return nil }
        guard let message = obj["message"] as? [String: Any],
              let model = message["model"] as? String,
              let usage = message["usage"] as? [String: Any] else { return nil }

        let input = intval(usage["input_tokens"])
        let output = intval(usage["output_tokens"])
        let cacheCreate = intval(usage["cache_creation_input_tokens"])
        let cacheRead = intval(usage["cache_read_input_tokens"])
        let cacheCreate1h = intval((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"])
        let speedMultiplier = usage["speed"] as? String == "fast" ? CostPricing.fastModeMultiplier : 1
        if input == 0, output == 0, cacheCreate == 0, cacheRead == 0 { return nil }

        let msgId = message["id"] as? String ?? ""
        let reqId = obj["requestId"] as? String ?? ""
        let hasDedupKey = !(msgId.isEmpty && reqId.isEmpty)
        let dedupKey = msgId + "|" + reqId
        if hasDedupKey, !seen.insert(dedupKey).inserted { return dedupKey }

        let resolved = models.resolve(model)
        let cost = resolved.pricing.flatMap {
            CostPricing.claudeCostUSD(input: input, cacheRead: cacheRead,
                cacheCreation: cacheCreate, cacheCreation1h: cacheCreate1h, output: output, pricing: $0)
        }.map { $0 * speedMultiplier }
        let nanos = cost.map { Int(($0 * 1_000_000_000).rounded()) } ?? 0
        let key = resolved.model
        var dayModels = buckets[dayKey] ?? [:]
        dayModels[key] = (dayModels[key] ?? ModelTokenTotals()) + ModelTokenTotals(
            input: input, cacheRead: cacheRead, cacheCreation: cacheCreate, cacheCreation1h: cacheCreate1h,
            output: output, costNanos: nanos, requestCount: 1, pricedCount: cost == nil ? 0 : 1)
        buckets[dayKey] = dayModels
        return hasDedupKey ? dedupKey : nil
    }

    nonisolated private func intval(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
}
