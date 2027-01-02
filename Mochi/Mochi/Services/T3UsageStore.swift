import Foundation
import Observation

/// The limits of every account signed in to T3 Code on this Mac, read with T3's own
/// `t3 usage limits` command. It reports what T3 already knows, so nothing here signs in anywhere.
@MainActor @Observable
final class T3UsageStore {
    static let shared = T3UsageStore()

    nonisolated static let launcherPath = NSHomeDirectory() + "/.t3/bin/t3"
    nonisolated static let cacheKey = "t3UsageAccounts"
    nonisolated static let hiddenDriversKey = "t3UsageHiddenDrivers"
    /// T3 checks its accounts about this often, so asking more would only repeat the answer.
    static let pollInterval: TimeInterval = 300
    /// Without an answer for this long, T3 is closed and the numbers are its last ones.
    static let staleAfter: TimeInterval = 660

    private(set) var accounts: [T3UsageAccount]
    /// True while T3 isn't answering and the numbers shown are old.
    private(set) var isStale: Bool
    /// Providers the user switched off in Settings: no sessions, usage or warnings.
    private(set) var hiddenDrivers: Set<String>

    @ObservationIgnored private var readAt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private let hasLauncher: () -> Bool
    private let read: @Sendable () async -> Data?
    private let hasOwnReading: @MainActor (AgentProvider) -> Bool

    private struct Cache: Codable {
        let readAt: Date
        let accounts: [T3UsageAccount]
    }

    init(
        defaults: UserDefaults = .standard,
        hasLauncher: @escaping () -> Bool = { FileManager.default.isExecutableFile(atPath: T3UsageStore.launcherPath) },
        read: @escaping @Sendable () async -> Data? = { await T3UsageStore.readLimits() },
        hasOwnReading: @escaping @MainActor (AgentProvider) -> Bool = { T3UsageStore.mochiReads($0) }
    ) {
        self.defaults = defaults
        self.hasLauncher = hasLauncher
        self.read = read
        self.hasOwnReading = hasOwnReading
        let cache = defaults.data(forKey: Self.cacheKey).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
        accounts = cache?.accounts ?? []
        readAt = cache?.readAt
        isStale = cache.map { Date().timeIntervalSince($0.readAt) > Self.staleAfter } ?? false
        hiddenDrivers = Set(defaults.stringArray(forKey: Self.hiddenDriversKey) ?? [])
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    // MARK: Pools

    /// Every provider with limits to show: Mochi's own providers first, then the rest by name.
    var pools: [UsagePool] {
        let known = ["claudeAgent", "codex", "antigravity"]
        return Dictionary(grouping: accounts) { T3CodeProviderMapper.provider(driver: $0.driver).t3Driver ?? $0.driver }
            .filter { $0.value.contains { !$0.windows.isEmpty } }
            .map { UsagePool(driver: $0.key, accounts: $0.value, isStale: isStale) }
            .sorted {
                let left = known.firstIndex(of: $0.driver) ?? known.count
                let right = known.firstIndex(of: $1.driver) ?? known.count
                return left == right ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : left < right
            }
    }

    /// T3's numbers for a provider. For one Mochi can also read itself, they take over when there are several
    /// accounts to combine, or when Mochi has no reading; otherwise Mochi's own are fresher.
    func pool(for provider: AgentProvider) -> UsagePool? {
        guard let pool = pools.first(where: { $0.provider == provider }) else { return nil }
        return pool.accounts.count(where: { !$0.windows.isEmpty }) > 1 || !hasOwnReading(provider) ? pool : nil
    }

    /// Every provider signed in to T3 that only T3 knows about, with or without limits to show.
    var otherProviders: [AgentProvider] {
        Set(accounts.map { T3CodeProviderMapper.provider(driver: $0.driver) })
            .filter { $0.t3Driver != nil }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Providers only T3 knows about, such as Grok Build.
    var otherPools: [UsagePool] {
        pools.filter { $0.provider.t3Driver != nil }
    }

    var visibleOtherPools: [UsagePool] {
        otherPools.filter { !hiddenDrivers.contains($0.driver) }
    }

    /// What Settings last saved, for code that runs before or away from the store.
    nonisolated static func isHidden(driver: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.stringArray(forKey: hiddenDriversKey)?.contains(driver) == true
    }

    func setHidden(_ isHidden: Bool, driver: String) {
        if isHidden { hiddenDrivers.insert(driver) } else { hiddenDrivers.remove(driver) }
        defaults.set(hiddenDrivers.sorted(), forKey: Self.hiddenDriversKey)
    }

    private static func mochiReads(_ provider: AgentProvider) -> Bool {
        switch provider {
        case .claude: ClaudeUsageServices.shared.current.hasUsageData
        case .codex: CodexUsageService.shared.hasUsageData || CodexUsageService.shared.hasUnlimitedCredits
        case .gemini: AntigravityUsageService.shared.hasData
        case .t3: false
        }
    }

    // MARK: Reading

    func startPolling() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !AnimationVisibility.shared.isIdleForBackgroundWork else { return }
                self?.refresh()
            }
        }
        timer.tolerance = Self.pollInterval * 0.1
        self.timer = timer
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Call when the numbers come into view; a recent reading is left alone.
    func refreshIfOlder(than age: TimeInterval = 60) {
        guard readAt.map({ Date().timeIntervalSince($0) > age }) ?? true else { return }
        refresh()
    }

    private func refresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            await self?.refreshNow()
            self?.refreshTask = nil
        }
    }

    func refreshNow(now: Date = Date()) async {
        guard hasLauncher() else {
            // T3 was never here, or was removed along with its accounts.
            if !accounts.isEmpty { accounts = [] }
            defaults.removeObject(forKey: Self.cacheKey)
            readAt = nil
            isStale = false
            return
        }
        guard let data = await read(), !Task.isCancelled,
              let report = try? JSONDecoder().decode(T3UsageReport.self, from: data) else {
            let stale = readAt.map { now.timeIntervalSince($0) > Self.staleAfter } ?? false
            if isStale != stale { isStale = stale }
            return
        }
        let previous = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let latest = report.accounts.map { account in
            // T3 answers without limits for a moment after it starts.
            guard account.windows.isEmpty, let held = previous[account.id],
                  let checkedAt = held.checkedAt, now.timeIntervalSince(checkedAt) < Self.staleAfter else { return account }
            return held
        }
        if accounts != latest { accounts = latest }
        readAt = now
        if isStale { isStale = false }
        if let cache = try? JSONEncoder().encode(Cache(readAt: now, accounts: latest)) {
            defaults.set(cache, forKey: Self.cacheKey)
        }
    }

    @concurrent nonisolated private static func readLimits() async -> Data? {
        runProcessWithTimeout(executablePath: launcherPath, arguments: ["usage", "limits"], commandTimeout: 15)
    }
}
