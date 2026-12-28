import Foundation
import Observation
import os

@MainActor
@Observable
final class CostHistoryStore {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    private(set) var report: DailyCostReport?
    private(set) var buckets: DayModelBuckets = [:]
    private(set) var isScanning = false
    private(set) var lastScan: Date?

    let windowDays: Int
    let calendar: Calendar
    private let provider: CostProvider
    private let scanProvider: @Sendable (Date) async -> DayModelBuckets
    private var timer: Timer?
    static let idleRefreshInterval: TimeInterval = 300
    static let busyRefreshInterval: TimeInterval = 90
    /// Whether any session is working right now. Spend changes mostly then, so scans run more often.
    var isAnySessionProcessing: @MainActor () -> Bool = { false }
    var currentRefreshInterval: TimeInterval {
        isAnySessionProcessing() ? Self.busyRefreshInterval : Self.idleRefreshInterval
    }
    /// Scheduled scans skip while the Mac or its display sleeps.
    var isIdleForBackgroundWork: @MainActor () -> Bool = { AnimationVisibility.shared.isIdleForBackgroundWork }
    private let newlyUnpricedRetryInterval: TimeInterval = 60 * 60
    private let pricingRetryInterval: TimeInterval = 24 * 60 * 60
    private let pricingCatalog: PricingCatalog?
    private let pricingClock: PricingRefreshClock
    private var needsRescan = false

    init(windowDays: Int = 30, calendar: Calendar = .autoupdatingCurrent, provider: CostProvider = .claude,
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = nil
        self.pricingClock = PricingRefreshClock()
    }

    convenience init(windowDays: Int = 30, calendar: Calendar = .autoupdatingCurrent,
                     provider: CostProvider = .claude,
                     pricing: PricingCatalog,
                     pricingClock: PricingRefreshClock = PricingRefreshClock(),
                     projectsRoots: [URL],
                     cacheURL: URL) {
        self.init(windowDays: windowDays, calendar: calendar, provider: provider,
                  pricing: pricing, pricingClock: pricingClock,
                  roots: { projectsRoots }, cacheURL: cacheURL)
    }

    convenience init(windowDays: Int = 30, calendar: Calendar = .autoupdatingCurrent,
                     provider: CostProvider = .claude,
                     pricing: PricingCatalog,
                     pricingClock: PricingRefreshClock = PricingRefreshClock(),
                     roots: @escaping @Sendable () async -> [URL],
                     cacheURL: URL) {
        // Only this store uses its cache file, so after the first load it keeps the latest cache in memory,
        // along with the copy last written, to write the file only when the two differ.
        let caches = OSAllocatedUnfairLock<(latest: CostUsageCache, saved: CostUsageCache)?>(initialState: nil)
        self.init(windowDays: windowDays, calendar: calendar, provider: provider, pricingCatalog: pricing,
                  pricingClock: pricingClock) { now in
            await Task.detached(priority: .utility) {
                // The suffix makes Codex logs counted before repeated usage was skipped get counted again.
                let sig = pricing.signature() + (provider == .codex ? "-2" : "")
                let timeZoneID = calendar.timeZone.identifier
                let (latest, saved) = caches.withLock { $0 } ?? {
                    let loaded = CostUsageCacheStore.load(url: cacheURL)
                    return (loaded, loaded)
                }()
                let directories = await roots()
                let cache = latest.reconciled(withPricingSignature: sig, timeZoneIdentifier: timeZoneID)
                var scanned = Self.scan(cache: cache, now: now, provider: provider, roots: directories,
                                        pricing: pricing, windowDays: windowDays, calendar: calendar)
                scanned.pricingSignature = sig
                scanned.timeZoneIdentifier = timeZoneID
                let updated = scanned
                let isSaved = updated == saved || CostUsageCacheStore.save(updated, to: cacheURL)
                caches.withLock { $0 = (updated, isSaved ? updated : saved) }
                return updated.buckets
            }.value
        }
    }

    nonisolated private static func scan(cache: CostUsageCache, now: Date, provider: CostProvider,
                                         roots: [URL], pricing: PricingCatalog,
                                         windowDays: Int, calendar: Calendar) -> CostUsageCache {
        switch provider {
        case .claude:
            return ClaudeCostScanner(projectsRoots: roots, pricing: pricing, windowDays: windowDays, calendar: calendar)
                .scan(cache: cache, now: now)
        case .codex:
            return CodexCostScanner(projectsRoots: roots, pricing: pricing, windowDays: windowDays, calendar: calendar)
                .scan(cache: cache, now: now)
        case .gemini:
            return GeminiCostScanner(roots: { roots }, pricing: pricing, windowDays: windowDays, calendar: calendar)
                .scan(cache: cache, now: now)
        }
    }

    init(windowDays: Int, calendar: Calendar, provider: CostProvider, pricingCatalog: PricingCatalog,
         pricingClock: PricingRefreshClock = PricingRefreshClock(),
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = pricingCatalog
        self.pricingClock = pricingClock
    }

    func start() {
        guard timer == nil else { return }
        Task { await refresh() }
        armTimer()
    }

    private func armTimer() {
        timer?.invalidate()
        // WHY: Always tick at the busy cadence so a session that starts working is noticed within
        // one tick; while nothing is processing, `tick` skips scans until the idle interval passes.
        timer = Timer.scheduledTimer(withTimeInterval: Self.busyRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        // Lets macOS coalesce the wakeup with other timers; scans need no precise timing.
        timer?.tolerance = Self.busyRefreshInterval * 0.1
    }

    /// One timer tick: skipped while the Mac sleeps, and while idle until `idleRefreshInterval`
    /// has passed since the last scan.
    func tick(now: Date = Date()) async {
        guard !isIdleForBackgroundWork() else { return }
        if !isAnySessionProcessing(), let lastScan,
           now.timeIntervalSince(lastScan) < Self.idleRefreshInterval { return }
        await refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() async {
        let now = Date()
        guard let buckets = await scanAndPublish(),
              let catalog = pricingCatalog, catalog.canRefreshFromNetwork else { return }
        let unpricedModels = Self.unpricedModels(in: buckets)
        guard shouldRefreshPricing(unpricedModels: unpricedModels, now: now) else { return }
        // The fetch runs outside isScanning so a slow models.dev never blocks timer scans.
        pricingClock.lastRefresh = now
        let result = await catalog.refreshFromNetwork()
        if result != .failed {
            pricingClock.fetchedUnpricedModels.formUnion(unpricedModels)
        }
        if result == .changed {
            await scanAndPublish(rescanIfBusy: true)
        }
    }

    /// Overlapping timer ticks are dropped. The post-fetch call instead makes a running scan
    /// go once more, so a scan that began before new pricing arrived is never the last one published.
    @discardableResult
    private func scanAndPublish(rescanIfBusy: Bool = false) async -> DayModelBuckets? {
        if isScanning {
            if rescanIfBusy { needsRescan = true }
            return nil
        }
        isScanning = true
        defer { isScanning = false }
        var buckets: DayModelBuckets
        repeat {
            needsRescan = false
            let now = Date()
            buckets = await scanProvider(now)
            publish(buckets, now: now)
        } while needsRescan
        return buckets
    }

    private func publish(_ buckets: DayModelBuckets, now: Date) {
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1),
                                        to: calendar.startOfDay(for: now))!
        self.buckets = buckets
        report = DailyCostReport.make(
            provider: provider, buckets: buckets,
            windowStart: windowStart, today: now, calendar: calendar)
        lastScan = now
    }

    /// Fetches once at launch. After that, a model unpriced since the last successful fetch, such as one
    /// released since, is retried hourly; models still unpriced after one, like ones behind a proxy, daily.
    private func shouldRefreshPricing(unpricedModels: Set<String>, now: Date) -> Bool {
        guard let lastPricingRefresh = pricingClock.lastRefresh else { return true }
        guard !unpricedModels.isEmpty else { return false }
        let hasNewlyUnpriced = !unpricedModels.isSubset(of: pricingClock.fetchedUnpricedModels)
        return now.timeIntervalSince(lastPricingRefresh)
            >= (hasNewlyUnpriced ? newlyUnpricedRetryInterval : pricingRetryInterval)
    }

    private static func unpricedModels(in buckets: DayModelBuckets) -> Set<String> {
        Set(buckets.values.flatMap { models in
            models.filter { $0.value.pricedCount < $0.value.requestCount }.keys
        })
    }
}

// MARK: - Shared singletons

extension CostHistoryStore {
    /// One price list for every Claude account's store.
    static let claudePricing = pricingCatalog(for: .claude)
    private static let claudePricingClock = PricingRefreshClock()

    static let shared = makeStore(
        provider: .claude, pricing: claudePricing, pricingClock: claudePricingClock,
        projectsRoots: [homeURL(".claude/projects")], cacheFile: "claude.json")

    /// The folder the shared Claude store reads, so the account store can reuse it for that account.
    static let sharedClaudeDirectory = homeURL(".claude")

    /// Another Claude account's spend, read from its own config folder.
    static func claudeAccountStore(projectsRoot: URL, cacheFile: String) -> CostHistoryStore {
        makeStore(provider: .claude, pricing: claudePricing, pricingClock: claudePricingClock,
                  projectsRoots: [projectsRoot], cacheFile: cacheFile)
    }

    static let sharedCodex = makeStore(
        provider: .codex, pricing: pricingCatalog(for: .codex),
        roots: { await CodexCostScanner.logRoots(homes: CodexAccountStore.shared.costLogHomes) },
        cacheFile: "codex.json")

    static let sharedGemini = makeStore(
        provider: .gemini, pricing: pricingCatalog(for: .gemini),
        roots: { GeminiConversationFiles.roots(home: URL(fileURLWithPath: NSHomeDirectory())) },
        cacheFile: "gemini.json")

    private static func homeURL(_ sub: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(sub, isDirectory: true)
    }

    private static func cacheURL(_ file: String) -> URL {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            return cachesDir.appendingPathComponent("CostUsage/\(file)")
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".mochi/CostUsage/\(file)")
    }

    private static func pricingCatalog(for config: ProviderConfig) -> PricingCatalog {
        PricingCatalog(config: config, fallbackBundle: .main, snapshotURL: PricingCatalog.defaultSnapshotURL(for: config))
    }

    private static func makeStore(provider: CostProvider, pricing: PricingCatalog,
                                  pricingClock: PricingRefreshClock = PricingRefreshClock(),
                                  projectsRoots: [URL], cacheFile: String) -> CostHistoryStore {
        makeStore(provider: provider, pricing: pricing, pricingClock: pricingClock,
                  roots: { projectsRoots }, cacheFile: cacheFile)
    }

    private static func makeStore(provider: CostProvider, pricing: PricingCatalog,
                                  pricingClock: PricingRefreshClock = PricingRefreshClock(),
                                  roots: @escaping @Sendable () async -> [URL], cacheFile: String) -> CostHistoryStore {
        let store = CostHistoryStore(provider: provider, pricing: pricing, pricingClock: pricingClock,
                                     roots: roots, cacheURL: cacheURL(cacheFile))
        store.isAnySessionProcessing = { SessionStore.shared.sessions.values.contains { $0.isProcessing } }
        return store
    }
}

/// When a price list was last fetched. Stores sharing a price list share one, so it downloads once.
@MainActor
final class PricingRefreshClock {
    var lastRefresh: Date?
    /// Models that were unpriced when a fetch succeeded, so finding them unpriced again waits a day.
    var fetchedUnpricedModels: Set<String> = []

    // Default arguments are evaluated outside the main actor.
    nonisolated init() {}

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}
}
