import Foundation

/// One account signed in to T3 Code, with the limits T3 last read for it.
/// T3 also reports the account's email, which is never decoded, kept or shown.
nonisolated struct T3UsageAccount: Codable, Identifiable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        let id: String
        let kind: String
        let label: String
        let quota: QuotaPeriod

        /// How much is used now; a window whose reset has passed starts over at zero.
        func percentUsed(now: Date) -> Double {
            if let resetDate = quota.resetDate, resetDate <= now { return 0 }
            return min(max(quota.utilization, 0), 100)
        }
    }

    let id: String
    let driver: String
    let name: String
    let plan: String?
    let checkedAt: Date?
    var windows: [Window]

    /// Used up: nothing more can run on this account until a session or weekly limit resets.
    func isOut(now: Date = Date()) -> Bool {
        windows.contains { UsagePool.mainKinds.contains($0.kind) && $0.percentUsed(now: now) >= 100 }
    }
}

/// Every T3 account of one provider, with each limit averaged across them.
nonisolated struct UsagePool: Identifiable, Equatable, Sendable {
    static let mainKinds = [UsagePeriodDisplay.sessionID, UsagePeriodDisplay.weeklyID]

    let driver: String
    let accounts: [T3UsageAccount]
    /// True once T3 Code stopped answering, so these are its last numbers.
    var isStale = false

    var id: String { driver }

    /// A lone account keeps the name it has in T3; several share the provider's own.
    var name: String {
        accounts.count == 1 ? accounts[0].name : Self.providerName(driver)
    }

    var agentProvider: AgentProvider? { T3CodeProviderMapper.agentProvider(from: driver) }

    /// When the oldest of these numbers was read.
    var checkedAt: Date? { accounts.compactMap(\.checkedAt).min() }

    struct Limit: Identifiable, Equatable, Sendable {
        struct Member: Identifiable, Equatable, Sendable {
            /// The account's id.
            let id: String
            let percentUsed: Int
            let resetDate: Date?
        }

        let id: String
        let title: String
        /// The accounts that have this limit, in account order.
        let members: [Member]
        /// The average, rounded so that it always agrees with the "% left" T3 shows.
        let percentUsed: Int
        /// The next reset that gives something back, else the next one of any kind.
        let resetDate: Date?
        /// How far `percentUsed` drops at that reset.
        let percentBack: Int

        var quota: QuotaPeriod { QuotaPeriod(utilization: Double(percentUsed), resetDate: resetDate) }
    }

    /// Session and weekly first, then the rest in T3's order.
    func limits(now: Date = Date()) -> [Limit] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var found: [String: [(account: String, window: T3UsageAccount.Window)]] = [:]
        for account in accounts {
            var seen: Set<String> = []
            for window in account.windows {
                // Plans number their windows differently, so the main ones are matched by kind.
                let isMain = Self.mainKinds.contains(window.kind) && !seen.contains(window.kind)
                let key = isMain ? window.kind : "\(window.kind).\(window.id)"
                guard seen.insert(key).inserted else { continue }
                if titles[key] == nil {
                    order.append(key)
                    // Shown under "Limits", so "Monthly credit limit" needn't say it again.
                    titles[key] = Self.dropping(" limit", from: window.label)
                }
                found[key, default: []].append((account.id, window))
            }
        }
        let main = Self.mainKinds.filter(order.contains)
        return (main + order.filter { !main.contains($0) }).map { key in
            Self.limit(id: key, title: titles[key] ?? key, windows: found[key] ?? [], now: now)
        }
    }

    /// The limit that stands for the provider: the preferred one, else the other main one, else the fullest.
    func mainLimit(preferring period: MainUsageBarPeriod, now: Date = Date()) -> Limit? {
        let limits = limits(now: now)
        let preferred: [String] = period == .weekly ? Self.mainKinds.reversed() : Self.mainKinds
        return preferred.lazy.compactMap { kind in limits.first { $0.id == kind } }.first
            ?? limits.reduce(nil) { best, next in
                guard let best else { return next }
                return next.percentUsed > best.percentUsed ? next : best
            }
    }

    private static func limit(
        id: String, title: String, windows: [(account: String, window: T3UsageAccount.Window)], now: Date
    ) -> Limit {
        let used = windows.map { $0.window.percentUsed(now: now) }
        let count = Double(max(windows.count, 1))
        let resets = zip(windows, used).compactMap { entry, used in
            entry.window.quota.resetDate.flatMap { $0 > now ? (date: $0, used: used) : nil }
        }
        let next = resets.filter { $0.used > 0 }.min { $0.date < $1.date } ?? resets.min { $0.date < $1.date }
        return Limit(
            id: id,
            title: title,
            members: zip(windows, used).map { entry, used in
                Limit.Member(
                    id: entry.account,
                    percentUsed: percent(used),
                    resetDate: entry.window.quota.resetDate.flatMap { $0 > now ? $0 : nil }
                )
            },
            percentUsed: percent(used.reduce(0, +) / count),
            resetDate: next?.date,
            percentBack: Int(((next?.used ?? 0) / count).rounded())
        )
    }

    /// Rounds what's left, as T3 does, so 11.5% used reads 11% here and 89% left there.
    private static func percent(_ used: Double) -> Int {
        100 - Int((100 - used).rounded())
    }

    static func dropping(_ suffix: String, from text: String) -> String {
        text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text
    }

    static func providerName(_ driver: String) -> String {
        switch driver {
        case "claudeAgent": "Claude"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "cursor": "Cursor"
        case "opencode": "OpenCode"
        default: driver.prefix(1).uppercased() + driver.dropFirst()
        }
    }
}

/// What `t3 usage limits` prints, minus everything Mochi doesn't need.
nonisolated struct T3UsageReport: Decodable {
    let accounts: [T3UsageAccount]

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try values.decode([Lossy<Account>].self, forKey: .accounts).compactMap { $0.value?.account }
    }

    private enum CodingKeys: String, CodingKey { case accounts }

    /// One entry in a shape Mochi doesn't know must not hide the others.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct Account: Decodable {
        let id: String
        let driver: String
        let displayName: String?
        let plan: String?
        let limits: Limits?

        struct Limits: Decodable {
            let checkedAt: String?
            let windows: [Lossy<Window>]?
        }

        struct Window: Decodable {
            let id: String
            let kind: String
            let label: String
            let usedPercent: Double
            let resetsAt: String?
        }

        var account: T3UsageAccount {
            T3UsageAccount(
                id: id,
                driver: driver,
                name: displayName.flatMap { $0.isEmpty ? nil : $0 } ?? UsagePool.providerName(driver),
                plan: plan.map { UsagePool.dropping(" Subscription", from: $0) },
                checkedAt: limits?.checkedAt.flatMap(ISO8601Timestamps.date(from:)),
                windows: (limits?.windows ?? []).compactMap(\.value).map {
                    T3UsageAccount.Window(
                        id: $0.id, kind: $0.kind, label: $0.label,
                        quota: QuotaPeriod(utilization: $0.usedPercent, resetsAt: $0.resetsAt)
                    )
                }
            )
        }
    }
}
