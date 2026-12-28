import Foundation

/// One cost history per Claude account running mochi, read from that account's own folder.
/// The account in `~/.claude` reuses the shared store, which already reads that folder.
@MainActor
final class ClaudeCostStores {
    static let shared = ClaudeCostStores()

    private let sharedStore: CostHistoryStore
    private let sharedStoreKey: String
    private let sharedStoreDirectory: URL
    private let makeStore: @MainActor (ClaudeAccount, URL) -> CostHistoryStore
    /// Stores stay after their account is switched off, so switching it back on can't start a second
    /// scan of the same cache file while the first is still running.
    private var storesByProjects: [String: CostHistoryStore] = [:]
    private var activeProjects: Set<String> = []
    private var accountKeysWithMochi: Set<String> = []
    private var storesByAccount: [String: CostHistoryStore] = [:]

    init(
        sharedStore: CostHistoryStore = .shared,
        sharedStoreDirectory: URL = CostHistoryStore.sharedClaudeDirectory,
        makeStore: @escaping @MainActor (ClaudeAccount, URL) -> CostHistoryStore = { account, projects in
            let usualPath = account.directory.appendingPathComponent("projects", isDirectory: true).path
            let cacheKey = projects.path == usualPath ? account.key : projects.path
            return CostHistoryStore.claudeAccountStore(
                projectsRoot: projects,
                cacheFile: "claude-\(ClaudeAccountStore.storageSuffix(for: cacheKey)).json"
            )
        }
    ) {
        self.sharedStore = sharedStore
        self.sharedStoreKey = ClaudeAccountStore.key(for: sharedStoreDirectory)
        self.sharedStoreDirectory = sharedStoreDirectory
        self.makeStore = makeStore
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    var trackedAccountKeys: Set<String> {
        accountKeysWithMochi.subtracting([sharedStoreKey])
    }

    /// Mirrors the usage view's default fallback before there are enabled accounts.
    var activeStores: [CostHistoryStore] {
        accountKeysWithMochi.isEmpty ? [sharedStore] : Array(storesByAccount.values)
    }

    /// One account represents each projects folder in totals and account breakdowns.
    func store(for account: ClaudeAccount) -> CostHistoryStore? {
        storesByAccount[account.key]
    }

    func sync(with accounts: [ClaudeAccount]) {
        let sharedProjectsKey = Self.projectsRoot(in: sharedStoreDirectory).path
        var wanted = Set<String>()
        var projects = Set<String>()
        var byAccount: [String: CostHistoryStore] = [:]
        // Keep the usual account as the representative if another account shares its logs.
        let ordered = accounts.filter { $0.key == sharedStoreKey } + accounts.filter { $0.key != sharedStoreKey }
        for account in ordered where account.isMochiEnabled && wanted.insert(account.key).inserted {
            let root = Self.projectsRoot(in: account.directory)
            guard projects.insert(root.path).inserted else { continue }
            if root.path == sharedProjectsKey {
                byAccount[account.key] = sharedStore
            } else {
                let store = storesByProjects[root.path] ?? makeStore(account, root)
                storesByProjects[root.path] = store
                byAccount[account.key] = store
                store.start()
            }
        }

        for path in activeProjects.subtracting(projects) {
            storesByProjects[path]?.stop()
        }
        accountKeysWithMochi = wanted
        activeProjects = projects
        storesByAccount = byAccount
    }

    private static func projectsRoot(in directory: URL) -> URL {
        let path = ClaudeAccountStore.key(for: directory.appendingPathComponent("projects", isDirectory: true))
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
