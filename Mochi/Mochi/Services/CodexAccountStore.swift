import Foundation
import Observation

/// One ChatGPT login Codex runs under, and the home folders that sign in with it.
nonisolated struct CodexAccount: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let homeKeys: Set<String>
    let authFile: URL
    let isDefault: Bool
    let color: ClaudeAccountColor
}

/// The Codex accounts on this Mac, each with its own usage limits. Sessions, config and hooks can be
/// shared between homes (T3 Code's "shadow home"), so only `auth.json` tells accounts apart.
@MainActor @Observable
final class CodexAccountStore {
    static let shared = CodexAccountStore()

    private(set) var accounts: [CodexAccount] = []
    private(set) var mostRecentlyActiveAccountId: String?

    private let home: URL
    private let defaultHome: URL
    private let t3SettingsFile: URL
    private let defaultService: CodexUsageService
    private let makeService: @MainActor (URL) -> CodexUsageService
    private var services: [String: CodexUsageService] = [:]
    private var sessionHomes: Set<String> = []
    private var unknownT3Instances: Set<String> = []
    private var homesByT3Instance: [String: URL] = [:]
    private var isPolling = false

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaultHome: URL = CodexUsageAPI.authFileURL().deletingLastPathComponent(),
        t3SettingsFile: URL? = nil,
        defaultService: CodexUsageService = .shared,
        makeService: @escaping @MainActor (URL) -> CodexUsageService = {
            CodexUsageService(dependencies: .live(authFile: $0))
        }
    ) {
        self.home = home
        self.defaultHome = defaultHome
        self.t3SettingsFile = t3SettingsFile ?? home.appendingPathComponent(".t3/userdata/settings.json")
        self.defaultService = defaultService
        self.makeService = makeService
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    var showsAccountNames: Bool { accounts.count > 1 }

    var costLogHomes: [URL] {
        [home.appendingPathComponent(".codex", isDirectory: true), defaultHome] + accounts.flatMap { account in
            account.homeKeys.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
    }

    var hasUsageData: Bool {
        defaultService.hasUsageData || services.values.contains { $0.hasUsageData }
    }

    func service(for account: CodexAccount) -> CodexUsageService {
        if account.isDefault { return defaultService }
        if let service = services[account.id] { return service }
        let service = makeService(account.authFile)
        services[account.id] = service
        if isPolling { service.startPolling() }
        return service
    }

    /// The account a Codex session runs under, else the most recently active one.
    func account(forSession session: SessionData?) -> CodexAccount? {
        if let session, session.provider == .codex, let codexHome = session.codexHome {
            return account(forHome: codexHome)
        }
        return accounts.first { $0.id == mostRecentlyActiveAccountId } ?? accounts.first { $0.isDefault }
    }

    func service(forSession session: SessionData?) -> CodexUsageService {
        account(forSession: session).map(service(for:)) ?? defaultService
    }

    /// The name to show next to Codex usage, only when there's more than one account.
    func accountName(forSession session: SessionData?) -> String? {
        showsAccountNames ? account(forSession: session)?.name : nil
    }

    /// Called for Codex hook events, which report the home their session runs in.
    func noteSession(home codexHome: String) {
        guard codexHome.hasPrefix("/") else { return }
        let key = Self.key(for: URL(fileURLWithPath: codexHome, isDirectory: true))
        // A home discovery missed, such as one added since launch.
        if account(forHome: codexHome) == nil, sessionHomes.insert(key).inserted { refreshAccounts() }
        guard let id = account(forHome: codexHome)?.id, mostRecentlyActiveAccountId != id else { return }
        mostRecentlyActiveAccountId = id
    }

    /// The home a Codex instance set up in T3 Code runs in.
    func home(forT3Instance id: String) -> String? {
        if homesByT3Instance[id] == nil, id != "codex", unknownT3Instances.insert(id).inserted { refreshAccounts() }
        return (homesByT3Instance[id] ?? (id == "codex" ? defaultHome : nil))?.path
    }

    func startPolling() {
        isPolling = true
        refreshAccounts()
        defaultService.startPolling()
        services.values.forEach { $0.startPolling() }
    }

    func stopPolling() {
        isPolling = false
        defaultService.stopPolling()
        services.values.forEach { $0.stopPolling() }
    }

    /// Each service keeps to its own minimum refresh interval.
    func refreshUsage() async {
        let others = Array(services.values)
        await defaultService.refreshFromAPI()
        for service in others { await service.refreshFromAPI() }
    }

    func refreshAccounts() {
        let t3Homes = Self.t3Homes(settingsFile: t3SettingsFile, userHome: home, defaultHome: defaultHome)
        homesByT3Instance = Dictionary(t3Homes.map { ($0.instanceId, $0.home) }, uniquingKeysWith: { first, _ in first })
        let extraHomes = sessionHomes.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        let candidates = [defaultHome] + t3Homes.map(\.home) + Self.discoveredHomes(in: home) + extraHomes
        let names = Dictionary(
            t3Homes.compactMap { entry in entry.name.map { (Self.key(for: entry.home), $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let defaultKey = Self.key(for: defaultHome)

        var order: [String] = []
        var homes: [String: [URL]] = [:]
        var plans: [String: String] = [:]
        for candidate in candidates {
            let authFile = candidate.appendingPathComponent("auth.json")
            guard let data = try? Data(contentsOf: authFile),
                  case let .authenticated(auth) = CodexUsageAPI.authRead(from: data),
                  let id = auth.accountId else { continue }
            if homes[id] == nil { order.append(id) }
            homes[id, default: []].append(candidate)
            plans[id] = plans[id] ?? CodexUsageAPI.planType(auth.accessToken)
        }

        accounts = order.enumerated().compactMap { index, id in
            guard let directories = homes[id], let first = directories.first else { return nil }
            let keys = directories.map(Self.key(for:))
            let isDefault = keys.contains(defaultKey)
            let palette = ClaudeAccountColor.allCases
            return CodexAccount(
                id: id,
                name: keys.compactMap { names[$0] }.first
                    ?? (isDefault ? Self.planName(plans[id]) : Self.folderName(for: first, isDefault: false)),
                homeKeys: Set(keys),
                authFile: first.appendingPathComponent("auth.json"),
                isDefault: isDefault,
                // Starts on blue: Codex's own tint, where Claude's first account is orange.
                color: palette[(index + 1) % palette.count]
            )
        }

        // The default login keeps the shared service even while it's signed out.
        let wanted = Set(accounts.filter { !$0.isDefault }.map(\.id))
        for (id, service) in services where !wanted.contains(id) {
            service.stopPolling()
            services[id] = nil
        }
        accounts.forEach { _ = service(for: $0) }
    }

    private func account(forHome codexHome: String) -> CodexAccount? {
        let key = Self.key(for: URL(fileURLWithPath: codexHome, isDirectory: true))
        return accounts.first { $0.homeKeys.contains(key) }
    }

    nonisolated static func key(for directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// `.codex_business` → "Business".
    nonisolated static func folderName(for directory: URL, isDefault: Bool) -> String {
        guard !isDefault else { return String(localized: "Default") }
        let folder = directory.lastPathComponent
        let trimmed = folder.hasPrefix(".codex") ? String(folder.dropFirst(".codex".count)) : folder
        let words = trimmed.split { "-_. ".contains($0) }
        guard !words.isEmpty else { return String(localized: "Default") }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The main login has no folder name to go by, but its plan says whose it is.
    nonisolated static func planName(_ plan: String?) -> String {
        switch plan {
        case "free", "go", "plus", "pro": String(localized: "Personal")
        case "team", "business", "enterprise", "edu": String(localized: "Business")
        default: String(localized: "Default")
        }
    }

    nonisolated private static func discoveredHomes(in home: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.sorted()
            .filter { $0 == ".codex" || $0.hasPrefix(".codex_") || $0.hasPrefix(".codex-") }
            .map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// Codex instances set up in T3 Code, which may live anywhere and carry the user's own names.
    nonisolated static func t3Homes(
        settingsFile: URL, userHome: URL, defaultHome: URL
    ) -> [(instanceId: String, home: URL, name: String?)] {
        guard let data = try? Data(contentsOf: settingsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = root["providerInstances"] as? [String: Any] else { return [] }

        func directory(_ value: Any?) -> URL? {
            guard let path = (value as? String)?.trimmingCharacters(in: .whitespaces), !path.isEmpty else {
                return nil
            }
            if path == "~" { return userHome }
            if path.hasPrefix("~/") {
                return userHome.appendingPathComponent(String(path.dropFirst(2)), isDirectory: true)
            }
            return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }

        return instances.keys.sorted().compactMap { key in
            guard let instance = instances[key] as? [String: Any],
                  instance["driver"] as? String == "codex" else { return nil }
            let config = instance["config"] as? [String: Any]
            // A shadow home holds the login; `homePath` is what it shares everything else with.
            let home = directory(config?["shadowHomePath"]) ?? directory(config?["homePath"]) ?? defaultHome
            var name = (instance["displayName"] as? String)?.trimmingCharacters(in: .whitespaces)
            if let prefixed = name, prefixed.hasPrefix("Codex ") { name = String(prefixed.dropFirst(6)) }
            return (key, home, name?.isEmpty == false && name != "Codex" ? name : nil)
        }
    }
}
