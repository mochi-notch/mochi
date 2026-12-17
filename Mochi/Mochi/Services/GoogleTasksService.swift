import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class GoogleTasksService: ObservableObject {
    static let isIntegrationEnabled = false
    static let shared = GoogleTasksService()
    @Published private(set) var isBusy = false
    @Published private(set) var isConnecting = false
    @Published private(set) var message: String?
    @Published private(set) var lastRefresh: Date?
    @Published private var connection: GoogleTasksConnection?
    private var operation: Task<Void, Never>?
    private let defaults: UserDefaults
    private var generation = UUID()

    var isConnected: Bool { connection != nil }
    var defaultHour: Int {
        let stored = defaults.object(forKey: "googleTasksDefaultHour") as? Int ?? 18
        return (0...23).contains(stored) ? stored : 18
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // No browser, API requests or permission prompts on initialization.
        connection = KeychainManager.getGoogleTasksConnection()
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(GoogleTasksConnection.self, from: $0) }
    }

    func setDefaultHour(_ hour: Int) {
        guard (0...23).contains(hour) else { return }
        objectWillChange.send()
        defaults.set(hour, forKey: "googleTasksDefaultHour")
        DailyTaskStore.shared.updateGoogleDefaultHour(hour)
    }

    func connect() {
        guard Self.isIntegrationEnabled, !isBusy else { return }
        // A release can ship its own registered desktop client. Development builds
        // accept the owner's downloaded client JSON; never reuse another app's login.
        do {
            let client: GoogleTasksClient
            if let url = Bundle.main.url(forResource: "google-tasks-client", withExtension: "json") {
                client = try GoogleTasksClient.read(Data(contentsOf: url))
            } else if let savedClient = connection?.client {
                client = savedClient
            } else {
                let panel = NSOpenPanel()
                panel.title = "Set Up Google Tasks"
                panel.message = "Choose the OAuth Desktop app JSON for your Mochi Google Cloud project. Your Google account stays disconnected until you sign in."
                panel.allowedContentTypes = [.json]
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                let manager = NotchPanelManager.shared
                let wasPinned = manager.isPinned
                if !wasPinned { manager.togglePin() }
                defer { if manager.isPinned != wasPinned { manager.togglePin() } }
                NSApp.activate(ignoringOtherApps: true)
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                client = try GoogleTasksClient.read(Data(contentsOf: url))
            }
            isBusy = true
            isConnecting = true
            message = nil
            let generation = generation
            operation = Task {
                defer { if self.generation == generation { isBusy = false; isConnecting = false; operation = nil } }
                do {
                    let authorized = try await GoogleTasksOAuth.connect(client: client)
                    // Preserve the import namespace on reconnect so local overrides,
                    // completions and dismissals survive renewing consent.
                    let newConnection = GoogleTasksConnection(id: connection?.id ?? authorized.id,
                        client: authorized.client, accessToken: authorized.accessToken,
                        refreshToken: authorized.refreshToken, expiresAt: authorized.expiresAt)
                    try Task.checkCancellation()
                    guard self.generation == generation else { return }
                    guard persist(newConnection) else { throw GoogleTasksError.keychain }
                    connection = newConnection
                    isConnecting = false
                    try await pull(generation: generation)
                } catch is CancellationError { }
                catch { if self.generation == generation { message = safeMessage(error) } }
            }
        } catch { message = safeMessage(error) }
    }

    func cancelConnection() {
        guard isConnecting else { return }
        generation = UUID()
        operation?.cancel(); operation = nil
        isBusy = false; isConnecting = false
        message = nil
    }

    func disconnect() {
        guard !isBusy, let connection else { return }
        guard KeychainManager.setGoogleTasksConnection(nil) else { message = GoogleTasksError.keychain.localizedDescription; return }
        generation = UUID()
        DailyTaskStore.shared.detachGoogleTasks(connectionID: connection.id)
        self.connection = nil
        lastRefresh = nil
        message = nil
    }

    func refreshIfNeeded() {
        guard Self.isIntegrationEnabled else { return }
        guard lastRefresh.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        refresh()
    }

    func refresh() {
        guard Self.isIntegrationEnabled, isConnected, !isBusy else { return }
        isBusy = true
        message = nil
        let generation = generation
        operation = Task {
            defer { if self.generation == generation { isBusy = false; operation = nil } }
            do { try await pull(generation: generation) }
            catch is CancellationError { }
            catch { if self.generation == generation { message = safeMessage(error) } }
        }
    }

    private func pull(generation: UUID) async throws {
        guard var current = connection else { return }
        if current.expiresAt.timeIntervalSinceNow < 60 {
            current = try await GoogleTasksOAuth.refresh(current)
            try Task.checkCancellation()
            guard self.generation == generation else { return }
            guard persist(current) else { throw GoogleTasksError.keychain }
            connection = current
        }
        let snapshot: [GoogleTaskImport]
        do { snapshot = try await GoogleTasksAPI().fetch(accessToken: current.accessToken) }
        catch GoogleTasksError.reconnect {
            current = try await GoogleTasksOAuth.refresh(current)
            try Task.checkCancellation()
            guard self.generation == generation else { return }
            guard persist(current) else { throw GoogleTasksError.keychain }
            connection = current
            snapshot = try await GoogleTasksAPI().fetch(accessToken: current.accessToken)
        }
        try Task.checkCancellation()
        guard self.generation == generation else { return }
        DailyTaskStore.shared.mergeGoogle(snapshot, connectionID: current.id, defaultHour: defaultHour)
        lastRefresh = .now
    }

    private func persist(_ connection: GoogleTasksConnection) -> Bool {
        guard let data = try? JSONEncoder().encode(connection), let value = String(data: data, encoding: .utf8) else { return false }
        return KeychainManager.setGoogleTasksConnection(value)
    }

    private func safeMessage(_ error: Error) -> String {
        (error as? GoogleTasksError ?? .unavailable).localizedDescription
    }
}
