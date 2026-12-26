import Foundation

nonisolated enum GeminiConversationFiles {
    private static let geminiSubpaths = [
        ".gemini/antigravity/conversations",
        ".gemini/antigravity-cli/conversations",
        ".gemini/antigravity-ide/conversations",
    ]
    private static let t3ProvidersSubpath = ".t3/userdata/providers/antigravity"

    static func roots(home: URL) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []

        for subpath in geminiSubpaths {
            let candidate = home.appendingPathComponent(subpath, isDirectory: true)
            if isDirectory(candidate, fileManager: fm) {
                result.append(candidate)
            }
        }

        let t3Base = home.appendingPathComponent(t3ProvidersSubpath, isDirectory: true)
        if let profiles = try? fm.contentsOfDirectory(
            at: t3Base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) {
            for profile in profiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard isDirectory(profile, fileManager: fm) else { continue }
                let candidate = profile
                    .appendingPathComponent("antigravity-acp/conversations", isDirectory: true)
                if isDirectory(candidate, fileManager: fm) {
                    result.append(candidate)
                }
            }
        }

        return result
    }

    /// Lists `.db` files directly inside `roots`, combining each file's size and newest mtime
    /// with its `-wal` sibling when present. When two roots hold the same file name, the one
    /// modified last wins.
    static func list(in roots: [URL]) -> [CostLogFile] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let fm = FileManager.default
        var newestByName: [String: CostLogFile] = [:]

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries where url.pathExtension == "db" {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true,
                      let dbSize = values.fileSize else { continue }

                var totalSize = Int64(dbSize)
                var newestMtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0

                let walURL = URL(fileURLWithPath: url.path + "-wal")
                if let walValues = try? walURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   let walSize = walValues.fileSize {
                    totalSize += Int64(walSize)
                    let walMtime = walValues.contentModificationDate?.timeIntervalSince1970 ?? 0
                    newestMtime = max(newestMtime, walMtime)
                }

                let file = CostLogFile(url: url, size: totalSize, mtime: newestMtime)
                let name = url.lastPathComponent
                if let existing = newestByName[name] {
                    if file.mtime > existing.mtime {
                        newestByName[name] = file
                    }
                } else {
                    newestByName[name] = file
                }
            }
        }

        return newestByName.values.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

nonisolated final class GeminiCostScanner {
    private static let maxReplyCostUSD = 10_000.0

    let roots: @Sendable () -> [URL]
    let pricing: any ClaudePricingProviding
    let windowDays: Int
    let calendar: Calendar

    nonisolated init(roots: @escaping @Sendable () -> [URL],
                     pricing: any ClaudePricingProviding,
                     windowDays: Int,
                     calendar: Calendar) {
        self.roots = roots
        self.pricing = pricing
        self.windowDays = windowDays
        self.calendar = calendar
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    nonisolated func scan(cache input: CostUsageCache, now: Date) -> CostUsageCache {
        var cache = input
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1),
                                        to: calendar.startOfDay(for: now))!
        let sinceKey = DailyCostReport.dayKey(windowStart, calendar: calendar)
        let files = GeminiConversationFiles.list(in: roots())
        let presentNames = Set(files.map { $0.url.lastPathComponent })
        var models = ModelPricingLookup(pricing: pricing, normalize: CostPricing.normalizeGeminiModel)

        for file in files {
            let name = file.url.lastPathComponent
            if let existing = cache.files[name],
               existing.size == file.size,
               existing.mtime == file.mtime {
                continue
            }

            var fileBuckets: DayModelBuckets = [:]
            let outcome = GeminiConversationReader.read(file.url, now: now, since: windowStart) { record in
                let dayKey = DailyCostReport.dayKey(record.date, calendar: calendar)
                guard dayKey >= sinceKey else { return }
                let resolved = models.resolve(record.model)
                let listedCost = resolved.pricing.flatMap {
                    CostPricing.claudeCostUSD(
                        input: record.input,
                        cacheRead: record.cacheRead,
                        cacheCreation: 0,
                        cacheCreation1h: 0,
                        output: record.output,
                        pricing: $0
                    )
                }
                // An absurd price in the downloaded list must not become spend.
                let cost = listedCost.flatMap { (0...Self.maxReplyCostUSD).contains($0) ? $0 : nil }
                let nanos = cost.map { Int(($0 * 1_000_000_000).rounded()) } ?? 0
                fileBuckets[dayKey, default: [:]][resolved.model, default: ModelTokenTotals()] += ModelTokenTotals(
                    input: record.input,
                    cacheRead: record.cacheRead,
                    cacheCreation: 0,
                    cacheCreation1h: 0,
                    output: record.output,
                    costNanos: nanos,
                    requestCount: 1,
                    pricedCount: cost == nil ? 0 : 1
                )
            }
            switch outcome {
            case .unreadable:
                // Keep the previous state (if any) so the file is retried on the next scan.
                continue
            case .noUsage:
                fileBuckets = [:]
            case .complete:
                break
            }

            cache.files[name] = CostUsageCache.FileState(
                size: file.size,
                mtime: file.mtime,
                offset: 0,
                buckets: fileBuckets
            )
        }

        for (name, var state) in cache.files {
            if let buckets = state.buckets {
                let filtered = buckets.filter { $0.key >= sinceKey }
                state.buckets = filtered
                cache.files[name] = state
            }
            if !presentNames.contains(name), state.buckets?.isEmpty ?? true {
                cache.files[name] = nil
            }
        }

        cache.buckets = DailyCostReport.merged(cache.files.values.compactMap(\.buckets))
            .filter { $0.key >= sinceKey }
        return cache
    }
}
