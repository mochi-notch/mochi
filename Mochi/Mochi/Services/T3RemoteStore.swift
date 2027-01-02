import Foundation
import Observation
import SQLite3
import os.log

private nonisolated let t3RemoteLogger = Logger(subsystem: "com.mktaher.mochi", category: "T3Remote")

/// A server T3 Code on this Mac is linked to.
nonisolated struct T3LinkedEnvironment: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let address: URL
}

/// Shows threads and subagents that run on other machines' T3 Code servers.
@Observable
final class T3RemoteStore {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = T3RemoteStore()

    enum Status: Equatable {
        case connecting
        case connected
        case unreachable
        /// Access ran out or was revoked, so the server has to be connected again.
        case needsPairing
    }

    private(set) var servers: [T3RemoteServer] = []
    private(set) var statuses: [String: Status] = [:]
    /// Servers T3 Code knows on this Mac that Mochi isn't connected to yet.
    private(set) var suggestions: [T3LinkedEnvironment] = []

    private static let activeInterval: Duration = .seconds(3)
    private static let idleInterval: Duration = .seconds(15)
    private static let retryInterval: Duration = .seconds(30)
    /// A short outage shouldn't clear the island.
    static let outageGrace: TimeInterval = 60
    /// Tokens last an hour. One that ran out while the Mac slept can still be renewed.
    private static let renewBefore: TimeInterval = 10 * 60

    @ObservationIgnored private let client: T3RemoteClient
    @ObservationIgnored private let loadServers: @Sendable (_ allowInteraction: Bool) throws -> String?
    @ObservationIgnored private let saveServers: @Sendable (String?) -> Bool
    @ObservationIgnored private let readLinkedEnvironments: @Sendable () -> [T3LinkedEnvironment]
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var monitors: [String: T3CodeSessionMonitor] = [:]
    @ObservationIgnored private var pollTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastReached: [String: Date] = [:]
    /// Each server's threads as last read, for when it lists one Mochi can't read.
    @ObservationIgnored private var lastThreads: [String: [String: (thread: T3RemoteThread, readAt: Date)]] = [:]
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private let pollsAutomatically: Bool

    init(
        client: T3RemoteClient = T3RemoteClient(),
        loadServers: @escaping @Sendable (_ allowInteraction: Bool) throws -> String? = {
            try KeychainManager.t3RemoteServers(allowInteraction: $0)
        },
        saveServers: @escaping @Sendable (String?) -> Bool = { KeychainManager.setT3RemoteServers($0) },
        readLinkedEnvironments: @escaping @Sendable () -> [T3LinkedEnvironment] = { T3LinkedEnvironmentReader.read() },
        now: @escaping @MainActor () -> Date = Date.init,
        pollsAutomatically: Bool = true
    ) {
        self.pollsAutomatically = pollsAutomatically
        self.client = client
        self.loadServers = loadServers
        self.saveServers = saveServers
        self.readLinkedEnvironments = readLinkedEnvironments
        self.now = now
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        // Servers that need permission to be read look missing here, so only found ones settle it.
        if !hasLoaded, let stored = try? loadServers(false) { use(stored) }
    }

    /// Connecting saves the whole list, so the servers saved earlier have to be read first, asking if needed.
    private func loadBeforeConnecting() async throws {
        guard !hasLoaded else { return }
        let load = loadServers
        do {
            let stored = try await Task.detached { try load(true) }.value
            if !hasLoaded { use(stored) }
        } catch {
            throw T3RemoteError.savedServersUnreadable
        }
    }

    private func use(_ stored: String?) {
        hasLoaded = true
        guard let stored else { return }
        // One unreadable entry must not take the others with it.
        let entries = try? JSONDecoder().decode([SavedServer].self, from: Data(stored.utf8))
        servers = entries?.compactMap(\.server) ?? []
        servers.forEach { startPolling($0.id) }
    }

    private struct SavedServer: Decodable {
        let server: T3RemoteServer?
        init(from decoder: Decoder) throws { server = try? T3RemoteServer(from: decoder) }
    }

    func stop() {
        isStarted = false
        pollTasks.values.forEach { $0.cancel() }
        pollTasks.removeAll()
    }

    func refreshSuggestions() async {
        let read = readLinkedEnvironments
        let linked = await Task.detached(priority: .utility) { read() }.value
        suggestions = linked.filter { environment in !servers.contains { $0.id == environment.id } }
    }

    /// Connects with a pairing link or code. An entered address wins over the link's, which may only
    /// work on the server itself.
    func connect(linkText: String, addressText: String) async throws {
        guard let link = T3PairingLink(linkText) else { throw T3RemoteError.invalidLink }
        let entered = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = entered.isEmpty ? link.address : T3PairingLink.address(from: entered) else {
            throw T3RemoteError.invalidLink
        }
        // Before pairing, because a link only works once.
        try await loadBeforeConnecting()
        let server = try await client.pair(address: address, code: link.code, now: now())
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        save()
        lastReached[server.id] = nil
        suggestions.removeAll { $0.id == server.id }
        startPolling(server.id)
    }

    func remove(_ id: String) {
        pollTasks.removeValue(forKey: id)?.cancel()
        servers.removeAll { $0.id == id }
        statuses[id] = nil
        lastReached[id] = nil
        lastThreads[id] = nil
        monitors.removeValue(forKey: id)?.applyPollResult(serverRunning: false, snapshots: nil)
        save()
    }

    // MARK: Polling

    private func startPolling(_ id: String) {
        pollTasks[id]?.cancel()
        statuses[id] = .connecting
        guard pollsAutomatically else { return }
        pollTasks[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = await self?.refresh(id) else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Reads one server and returns how long to wait before the next read, or nil to stop.
    func refresh(_ id: String) async -> Duration? {
        guard var server = servers.first(where: { $0.id == id }) else { return nil }
        do {
            var hasRenewed = false
            if server.expiresAt.timeIntervalSince(now()) < Self.renewBefore {
                guard let renewed = try await renew(server) else { return nil }
                server = renewed
                hasRenewed = true
            }
            let list: T3RemoteThreadList
            do {
                list = try await client.threads(on: server, now: now())
            } catch T3RemoteError.notAuthorized where !hasRenewed {
                // The token may have run out on the way, or by the server's clock. Only a refused renewal is final.
                guard let renewed = try await renew(server) else { return nil }
                server = renewed
                list = try await client.threads(on: server, now: now())
            }
            guard !Task.isCancelled, servers.contains(where: { $0.id == id }) else { return nil }
            let threads = addingUnreadable(to: list, from: id).filter(\.isShown)
            statuses[id] = .connected
            lastReached[id] = now()
            show(threads, from: server)
            return threads.contains(where: \.isLive) ? Self.activeInterval : Self.idleInterval
        } catch {
            guard !Task.isCancelled, servers.contains(where: { $0.id == id }) else { return nil }
            if error as? T3RemoteError == .notAuthorized {
                statuses[id] = .needsPairing
                hideThreads(of: id)
                return nil
            }
            if statuses[id] != .unreachable {
                t3RemoteLogger.info("A T3 server can't be read: \(String(describing: error as? T3RemoteError), privacy: .public)")
            }
            statuses[id] = .unreachable
            if now().timeIntervalSince(lastReached[id] ?? .distantPast) >= Self.outageGrace { hideThreads(of: id) }
            return Self.retryInterval
        }
    }

    /// Returns nil if the server was removed or connected again meanwhile. A new token is kept even when polling stops.
    private func renew(_ server: T3RemoteServer) async throws -> T3RemoteServer? {
        let renewed = try await client.renew(server, now: now())
        guard let index = servers.firstIndex(where: { $0.id == server.id && $0.key == server.key }) else { return nil }
        servers[index] = renewed
        save()
        return Task.isCancelled ? nil : renewed
    }

    /// A thread the server still lists hasn't ended, so one that can't be read stays as it was.
    private func addingUnreadable(to list: T3RemoteThreadList, from id: String) -> [T3RemoteThread] {
        let now = now()
        var known = Dictionary(list.threads.map { ($0.id, (thread: $0, readAt: now)) }, uniquingKeysWith: { $1 })
        var kept: [T3RemoteThread] = []
        for (threadId, last) in lastThreads[id] ?? [:] where known[threadId] == nil {
            // Without an ID it could be any missing thread, so those only get a short grace.
            guard list.unreadableIDs.contains(threadId)
                || (list.hasUnknownThreads && now.timeIntervalSince(last.readAt) < Self.outageGrace) else { continue }
            known[threadId] = last
            kept.append(last.thread)
        }
        lastThreads[id] = known
        return list.threads + kept
    }

    private func hideThreads(of id: String) {
        lastThreads[id] = nil
        monitors[id]?.applyPollResult(serverRunning: false, snapshots: nil)
    }

    private func show(_ threads: [T3RemoteThread], from server: T3RemoteServer) {
        let monitor = monitors[server.id] ?? makeMonitor(for: server.id)
        monitors[server.id] = monitor
        let shown = threads.compactMap { thread in thread.snapshot().map { (thread, $0) } }
        monitor.applyPollResult(serverRunning: true, snapshots: shown.map(\.1))

        for (thread, snapshot) in shown {
            SessionStore.shared.session(for: monitor.sessionKey(for: snapshot))?.updateRemote(RemoteSessionInfo(
                serverId: server.id,
                serverName: server.name,
                preview: thread.preview,
                turnStartedAt: thread.turnStartedAt
            ))
        }
    }

    private func makeMonitor(for id: String) -> T3CodeSessionMonitor {
        T3CodeSessionMonitor(
            // Never started, so it has nothing on this Mac to watch.
            homeURL: URL(fileURLWithPath: "/var/empty"),
            // Switching off an agent's hooks is about this Mac. Providers known only through T3 have one switch for all.
            hooksEnabled: { $0.t3Driver == nil || AppSettings.areHooksEnabled(for: $0) },
            activeHookSessionIDs: { [:] },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil },
            sessionNamespace: "remote:\(id):"
        )
    }

    private func save() {
        guard !servers.isEmpty else {
            _ = saveServers(nil)
            return
        }
        guard let data = try? JSONEncoder().encode(servers), saveServers(String(decoding: data, as: UTF8.self)) else {
            t3RemoteLogger.error("Couldn't save the T3 servers in the Keychain")
            return
        }
    }
}

/// Reads which servers T3 Code on this Mac is linked to. Names and addresses only.
nonisolated enum T3LinkedEnvironmentReader {
    static func read(
        databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/userdata/statev2.sqlite")
    ) -> [T3LinkedEnvironment] {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [] }
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(db, 100)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = "SELECT environment_id, label, urls_json FROM peer_environment_links ORDER BY label;"
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        var environments: [T3LinkedEnvironment] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columns = (0..<3).compactMap { sqlite3_column_text(statement, $0).map { String(cString: $0) } }
            guard columns.count == 3,
                  let urls = try? JSONDecoder().decode([String].self, from: Data(columns[2].utf8)),
                  let address = urls.lazy.compactMap(T3PairingLink.address(from:)).first else { continue }
            environments.append(T3LinkedEnvironment(id: columns[0], name: columns[1], address: address))
        }
        return environments
    }
}
