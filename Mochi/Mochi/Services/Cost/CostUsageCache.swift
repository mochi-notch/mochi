import Foundation

nonisolated struct CostUsageCache: Codable, Equatable {
    nonisolated struct CodexResume: Codable, Equatable {
        var model: String?
        var baseInput: Int?
        var baseCached: Int?
        var baseOutput: Int?
    }

    nonisolated struct FileState: Codable, Equatable {
        /// Matches no real file, so the file is read again.
        static let needsRereadSize: Int64 = -1

        var size: Int64
        var mtime: Double
        var offset: Int64
        var codexResume: CodexResume? = nil
        /// Dedup keys from the end of the last read, so a duplicate line written after a scan is still skipped.
        var recentDedupKeys: [String]? = nil
        /// Per-file bucket totals for scanners that re-read whole files instead of resuming from an offset.
        var buckets: DayModelBuckets? = nil
        var logIdentity: CostLogFile.Identity? = nil
        var logCheckpoint: CostLogFile.Checkpoint? = nil
        /// Contributions from a JSONL file read from the start, kept if it later disappears.
        var logBuckets: DayModelBuckets? = nil

        // One reply's duplicate lines share a key and are written back to back, so a scan can only
        // split the last reply or two; a few distinct keys per file keep the cache small.
        static let retainedDedupKeyCount = 4

        /// Distinct keys to remember after a read that started at `startOffset` and saw `newKeys`.
        func dedupKeys(afterReadingFrom startOffset: Int64, adding newKeys: [String]) -> [String] {
            var keys = startOffset > 0 ? (recentDedupKeys ?? []) : []
            for key in newKeys where keys.last != key {
                keys.append(key)
            }
            return Array(keys.suffix(Self.retainedDedupKeyCount))
        }
    }

    static let currentVersion = 3
    var version: Int
    var files: [String: FileState]
    var buckets: DayModelBuckets
    var pricingSignature: String? = nil
    var timeZoneIdentifier: String? = nil

    /// Buckets are keyed by local day, so a time zone change (e.g. travel) invalidates them.
    /// Files with their own buckets are read again, but keep the old ones until that works:
    /// a deleted or unreadable conversation would otherwise lose its spend.
    func reconciled(withPricingSignature signature: String, timeZoneIdentifier: String) -> CostUsageCache {
        if pricingSignature == signature, self.timeZoneIdentifier == timeZoneIdentifier { return self }
        let retained = files.filter { $0.value.buckets != nil }.mapValues { state in
            var stale = state
            stale.size = FileState.needsRereadSize
            return stale
        }
        return CostUsageCache(version: Self.currentVersion, files: retained, buckets: [:],
                              pricingSignature: signature, timeZoneIdentifier: timeZoneIdentifier)
    }
}

nonisolated enum CostUsageCacheStore {
    static func load(url: URL) -> CostUsageCache {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CostUsageCache.self, from: data),
              decoded.version == CostUsageCache.currentVersion
        else { return CostUsageCache(version: CostUsageCache.currentVersion, files: [:], buckets: [:], pricingSignature: nil) }
        return decoded
    }

    /// True when the cache reached the file.
    @discardableResult
    static func save(_ cache: CostUsageCache, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString)")
        guard let data = try? JSONEncoder().encode(cache), (try? data.write(to: tmp, options: .atomic)) != nil
        else { return false }
        return (try? FileManager.default.replaceItemAt(url, withItemAt: tmp)) != nil
    }
}
