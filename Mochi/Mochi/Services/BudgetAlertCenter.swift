import Combine
import Foundation

/// Watches Claude and Codex usage windows and today's spend, and shows a short notch moment the
/// first time a window passes 80% or 95%, or today's spend passes the daily budget. Each warning
/// fires once per window (or day) and is remembered across launches.
@MainActor
final class BudgetAlertCenter: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = BudgetAlertCenter()

    @Published private(set) var alert: BudgetAlert?
    @Published private(set) var isShowing = false
    private(set) var lastChangedAt = Date.distantPast

    private let defaults: UserDefaults
    private let displayDuration: Duration
    private var timer: Timer?
    private var hideTask: Task<Void, Never>?
    private var pending: [BudgetAlert] = []

    nonisolated static let firedKeysKey = "budgetAlertFiredKeys"
    static let checkInterval: TimeInterval = 60

    /// Checks skip while the Mac or its display sleeps; usage can't change much then.
    private let isIdleForBackgroundWork: @MainActor () -> Bool

    init(
        defaults: UserDefaults = .standard,
        displayDuration: Duration = .seconds(5),
        isIdleForBackgroundWork: @escaping @MainActor () -> Bool = { AnimationVisibility.shared.isIdleForBackgroundWork }
    ) {
        self.defaults = defaults
        self.displayDuration = displayDuration
        self.isIdleForBackgroundWork = isIdleForBackgroundWork
    }

    func start() {
        guard timer == nil else { return }
        // Let the usage services and cost scans load before the first look.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.check()
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduledCheck() }
        }
        timer?.tolerance = Self.checkInterval * 0.1
    }

    private func scheduledCheck() {
        guard !isIdleForBackgroundWork() else { return }
        check()
    }

    struct Snapshot {
        var claudeFiveHour: QuotaPeriod?
        var claudeWeekly: QuotaPeriod?
        var codexFiveHour: QuotaPeriod?
        var codexWeekly: QuotaPeriod?
        var todaySpendUSD: Double
        var day: String
        /// The default Codex account's name, when there are others to tell it from.
        var codexAccountName: String?
        var otherCodexAccounts: [CodexAccountWindows] = []

        struct CodexAccountWindows {
            let id: String
            let name: String
            let fiveHour: QuotaPeriod?
            let weekly: QuotaPeriod?
        }

        @MainActor static func current(now: Date = Date()) -> Snapshot {
            let claude = ClaudeUsageService.shared
            let codex = CodexUsageService.shared
            let codexAccounts = CodexAccountStore.shared
            // Stale numbers are held over from an earlier window and could warn about the past.
            return Snapshot(
                claudeFiveHour: claude.isUsageStale ? nil : claude.currentUsage,
                claudeWeekly: claude.isWeeklyUsageHeldOver ? nil : claude.currentWeeklyUsage,
                codexFiveHour: codex.isUsageStale ? nil : codex.currentUsage,
                codexWeekly: codex.isUsageStale ? nil : codex.currentWeeklyUsage,
                todaySpendUSD: todaySpend(
                    now: now, claude: ClaudeCostStores.shared, other: [.sharedCodex, .sharedGemini]),
                day: BudgetAlertCenter.dayString(now),
                codexAccountName: codexAccounts.showsAccountNames
                    ? codexAccounts.accounts.first(where: \.isDefault)?.name : nil,
                otherCodexAccounts: codexAccounts.accounts.filter { !$0.isDefault }.map { account in
                    let usage = codexAccounts.service(for: account)
                    return CodexAccountWindows(
                        id: account.id,
                        name: account.name,
                        fiveHour: usage.isUsageStale ? nil : usage.currentUsage,
                        weekly: usage.isUsageStale ? nil : usage.currentWeeklyUsage
                    )
                }
            )
        }
        static func todaySpend(now: Date, claude: ClaudeCostStores, other: [CostHistoryStore]) -> Double {
            (claude.activeStores + other).reduce(into: ModelTokenTotals()) { total, store in
                let day = DailyCostReport.dayKey(now, calendar: store.calendar)
                if let models = store.buckets[day] {
                    for model in models.values { total += model }
                }
            }.costUSD
        }
    }

    func check(_ snapshot: Snapshot? = nil) {
        let snapshot = snapshot ?? .current()
        let saved = Set(defaults.stringArray(forKey: Self.firedKeysKey) ?? [])
        var fired = saved
        var found: [BudgetAlert] = []

        let usageAlertsOn = MochiPreferences.bool(MochiPreferences.usageAlertsEnabledKey, in: defaults)
        typealias Window = (
            provider: AgentProvider, period: BudgetAlert.Period, quota: QuotaPeriod?, accountId: String?, accountName: String?
        )
        var windows: [Window] = [
            (.claude, .fiveHour, snapshot.claudeFiveHour, nil, nil),
            (.claude, .weekly, snapshot.claudeWeekly, nil, nil),
            (.codex, .fiveHour, snapshot.codexFiveHour, nil, snapshot.codexAccountName),
            (.codex, .weekly, snapshot.codexWeekly, nil, snapshot.codexAccountName),
        ]
        for account in snapshot.otherCodexAccounts {
            windows.append((.codex, .fiveHour, account.fiveHour, account.id, account.name))
            windows.append((.codex, .weekly, account.weekly, account.id, account.name))
        }
        // Keys worth keeping: every threshold of each open window, plus whatever we already
        // remembered for windows we couldn't read this time (so a stale refresh never re-warns).
        var keep = Set<String>()
        for (provider, period, quota, accountId, accountName) in windows {
            if let quota, !quota.isExpired {
                for threshold in BudgetAlert.usageThresholds {
                    keep.insert(BudgetAlert.usageKey(provider: provider, period: period, threshold: threshold, resetsAt: quota.resetsAt, accountId: accountId))
                }
                if usageAlertsOn,
                   let result = BudgetAlert.usageAlert(
                    provider: provider, period: period, quota: quota,
                    accountId: accountId, accountName: accountName, alreadyFired: fired) {
                    fired.insert(result.key)
                    fired.formUnion(result.alsoFired)
                    found.append(result.alert)
                }
            } else {
                keep.formUnion(fired.filter {
                    $0.hasPrefix(BudgetAlert.usageKeyPrefix(provider: provider, period: period, accountId: accountId))
                })
            }
        }

        let budget = MochiPreferences.dailyBudgetUSD(in: defaults)
        if let result = BudgetAlert.spendAlert(todayUSD: snapshot.todaySpendUSD, budgetUSD: budget, day: snapshot.day, alreadyFired: fired) {
            fired.insert(result.key)
            found.append(result.alert)
        }
        fired = BudgetAlert.pruned(fired, today: snapshot.day, liveUsageKeys: keep)

        if fired != saved {
            defaults.set(fired.sorted(), forKey: Self.firedKeysKey)
        }
        // Most urgent first; the rest follow one after another.
        pending.append(contentsOf: found.sorted { $0.isUrgent && !$1.isUrgent })
        showNextIfIdle()
    }

    private func showNextIfIdle() {
        guard !isShowing, !pending.isEmpty else { return }
        let next = pending.removeFirst()
        alert = next
        lastChangedAt = Date()
        isShowing = true
        react(to: next)
        hideTask?.cancel()
        hideTask = Task { [weak self, displayDuration] in
            try? await Task.sleep(for: displayDuration)
            guard !Task.isCancelled, let self else { return }
            self.isShowing = false
            try? await Task.sleep(for: .milliseconds(400))
            self.showNextIfIdle()
        }
    }

    /// The buddies look worried: sad near a limit, sobbing at 95% or over budget.
    private func react(to alert: BudgetAlert) {
        let emotion = alert.isUrgent ? MochiEmotion.sob : .sad
        for session in SessionStore.shared.sortedSessions where alert.provider == nil || session.provider == alert.provider {
            session.emotionState.recordEmotion(emotion.rawValue, intensity: 0.9, prompt: "")
        }
    }

    nonisolated static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
