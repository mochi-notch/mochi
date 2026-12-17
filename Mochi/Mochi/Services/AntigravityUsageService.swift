import Foundation

nonisolated struct AntigravityStatus: Decodable, Sendable {
    let state: String
    let quota: [String: Bucket]?
    let observedAt: Double

    struct Bucket: Decodable, Sendable {
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?
        enum CodingKeys: String, CodingKey {
            case remainingFraction = "remaining_fraction", resetTime = "reset_time", disabled
        }
    }
}

nonisolated enum AntigravityUsageCLI {
    private struct CLIResponse: Decodable {
        let status: String?
        let command: CommandPayload?

        struct CommandPayload: Decodable {
            let name: String?
            let data: GroupContainer?
        }

        struct GroupContainer: Decodable {
            let groups: [Group]?
        }

        struct Group: Decodable {
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let id: String
            let remainingFraction: Double?
            let resetTime: String?

            enum CodingKeys: String, CodingKey {
                case id
                case remainingFraction = "remaining_fraction"
                case resetTime = "reset_time"
            }
        }
    }

    static func resolveExecutableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [String] = []
        if let path = environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/agy" })
        }
        candidates.append(contentsOf: [
            homeURL.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ])

        var seen: Set<String> = []
        for candidate in candidates where seen.insert(candidate).inserted {
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    static func parseStatus(from data: Data, observedAt: Double) -> AntigravityStatus? {
        guard let decoded = try? JSONDecoder().decode(CLIResponse.self, from: data),
              decoded.status == "SUCCESS",
              decoded.command?.name == "usage",
              let groups = decoded.command?.data?.groups else {
            return nil
        }

        var quota: [String: AntigravityStatus.Bucket] = [:]
        for group in groups {
            for bucket in group.buckets ?? [] {
                guard let remaining = bucket.remainingFraction,
                      remaining.isFinite,
                      (0...1).contains(remaining) else {
                    continue
                }
                quota[bucket.id] = AntigravityStatus.Bucket(
                    remainingFraction: remaining,
                    resetTime: bucket.resetTime,
                    disabled: false
                )
            }
        }
        guard !quota.isEmpty else { return nil }
        return AntigravityStatus(state: "", quota: quota, observedAt: observedAt)
    }

    static func fetchStatus(now: @escaping @Sendable () -> Date = { Date() }) async -> AntigravityStatus? {
        guard let executableURL = resolveExecutableURL() else { return nil }
        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = ["usage", "--json"]
            let stdoutPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return nil
            }

            let timeoutTask = Task.detached {
                try? await Task.sleep(for: .seconds(8))
                if process.isRunning {
                    process.terminate()
                }
            }
            defer { timeoutTask.cancel() }

            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return parseStatus(from: data, observedAt: now().timeIntervalSince1970)
        }.value
    }
}

@MainActor @Observable
final class AntigravityUsageService {
    nonisolated deinit {}

    static let shared = AntigravityUsageService(history: GeminiQuotaHistory())
    private static let pollInterval: TimeInterval = 60
    private static let minimumRefreshInterval: TimeInterval = 20

    private(set) var periods: [String: QuotaPeriod] = [:]
    private(set) var updatedAt: Date?
    private(set) var quotaSeries: [String: GeminiQuotaSeries] = [:]
    private let history: GeminiQuotaHistory?

    private var pollTimer: (any UsagePollTimer)?
    private var isFetching = false
    private var lastFetchAttemptAt: Date?
    private let fetchStatus: @Sendable () async -> AntigravityStatus?
    private let now: @Sendable () -> Date
    private let schedulePoll: (TimeInterval, @escaping @MainActor () -> Void) -> any UsagePollTimer
    private let isIdleForBackgroundWork: @MainActor () -> Bool
    private var wakeObserver: MochiWakeObserver?

    init(
        history: GeminiQuotaHistory? = nil,
        fetchStatus: @escaping @Sendable () async -> AntigravityStatus? = { await AntigravityUsageCLI.fetchStatus() },
        now: @escaping @Sendable () -> Date = { Date() },
        schedulePoll: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> any UsagePollTimer = { interval, action in
            let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
                Task { @MainActor in action() }
            }
            timer.tolerance = interval * 0.1
            return LiveUsagePollTimer(timer: timer)
        },
        isIdleForBackgroundWork: @escaping @MainActor () -> Bool = { AnimationVisibility.shared.isIdleForBackgroundWork },
        notificationCenter: NotificationCenter = .default
    ) {
        self.history = history
        self.quotaSeries = Dictionary(grouping: history?.samples ?? [], by: \.bucket).mapValues(GeminiQuotaSeries.init)
        self.fetchStatus = fetchStatus
        self.now = now
        self.schedulePoll = schedulePoll
        self.isIdleForBackgroundWork = isIdleForBackgroundWork
        wakeObserver = MochiWakeObserver(center: notificationCenter) { [weak self] in
            // refreshFromCLI keeps to the minimum refresh interval.
            guard let self, self.pollTimer != nil, !self.isIdleForBackgroundWork() else { return }
            Task { await self.refreshFromCLI() }
        }
    }

    var isStale: Bool { updatedAt.map { now().timeIntervalSince($0) > 300 } ?? true }
    var hasData: Bool { !periods.isEmpty }
    var sessionUsage: QuotaPeriod? {
        let sorted = periods.keys.sorted()
        return sorted.first(where: { $0.hasPrefix("gemini") && ($0.contains("5h") || $0.contains("session")) }).flatMap { periods[$0] }
    }
    var weeklyUsage: QuotaPeriod? {
        let sorted = periods.keys.sorted()
        return sorted.first(where: { $0.hasPrefix("gemini") && $0.contains("weekly") }).flatMap { periods[$0] }
    }
    var primaryId: String? {
        periods.keys.sorted().first(where: { $0.hasPrefix("gemini") && $0.contains("weekly") })
            ?? periods.keys.sorted().first(where: { $0.hasPrefix("gemini") })
            ?? periods.keys.sorted().first
    }
    var primaryUsage: QuotaPeriod? { primaryId.flatMap { periods[$0] } }
    var primaryLabel: String { primaryId.map(Self.label) ?? "Gemini Usage" }

    static func label(_ id: String) -> String {
        id.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    func startPolling() async {
        stopPolling()
        pollTimer = schedulePoll(Self.pollInterval) { [weak self] in
            guard let self, !self.isIdleForBackgroundWork() else { return }
            Task { await self.refreshFromCLI() }
        }
        await refreshFromCLI(force: true)
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refreshFromCLI(force: Bool = false) async {
        guard !isFetching else { return }
        let current = now()
        if !force,
           let lastFetchAttemptAt,
           current.timeIntervalSince(lastFetchAttemptAt) < Self.minimumRefreshInterval {
            return
        }
        isFetching = true
        lastFetchAttemptAt = current
        defer { isFetching = false }

        guard let status = await fetchStatus() else { return }
        apply(status)
    }

    func apply(_ status: AntigravityStatus) {
        guard status.observedAt.isFinite,
              updatedAt.map({ status.observedAt >= $0.timeIntervalSince1970 }) ?? true,
              let quotas = status.quota else { return }
        periods = quotas.reduce(into: [:]) { result, entry in
            let (id, bucket) = entry
            guard bucket.disabled != true, let remaining = bucket.remainingFraction,
                  remaining.isFinite, (0...1).contains(remaining) else { return }
            result[id] = QuotaPeriod(utilization: (1 - remaining) * 100, resetsAt: bucket.resetTime)
        }
        updatedAt = Date(timeIntervalSince1970: status.observedAt)
        guard let history else { return }
        let previous = history.samples
        history.record(periods: periods, at: Date(timeIntervalSince1970: status.observedAt), now: now())
        if previous != history.samples {
            quotaSeries = Dictionary(grouping: history.samples, by: \.bucket).mapValues(GeminiQuotaSeries.init)
        }
    }
}
