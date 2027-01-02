import Foundation

/// The Claude account whose limits Mochi reads itself: the default one, or the first account running
/// mochi when the default doesn't. Limits for several accounts come from T3 Code.
@MainActor
final class ClaudeUsageServices {
    static let shared = ClaudeUsageServices()

    private let defaultService: ClaudeUsageService
    private let isUsageEnabled: () -> Bool
    private let makeService: @MainActor (ClaudeUsageAccount) -> ClaudeUsageService
    /// Stands in for the default account while that one doesn't run mochi.
    private var standIn: (account: ClaudeUsageAccount, service: ClaudeUsageService)?
    private var wakeObserver: MochiWakeObserver?

    init(
        defaultService: ClaudeUsageService = .shared,
        isUsageEnabled: @escaping () -> Bool = { AppSettings.isUsageEnabled },
        makeService: @escaping @MainActor (ClaudeUsageAccount) -> ClaudeUsageService = {
            ClaudeUsageService(dependencies: .live(for: $0))
        },
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaultService = defaultService
        self.isUsageEnabled = isUsageEnabled
        self.makeService = makeService
        wakeObserver = MochiWakeObserver(center: notificationCenter) { [weak self] in
            self?.refreshAfterWake()
        }
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    var current: ClaudeUsageService { standIn?.service ?? defaultService }

    func sync(with accounts: [ClaudeUsageAccount]) {
        let wanted = accounts.contains(.default) ? nil : accounts.first
        guard wanted != standIn?.account else { return }
        standIn?.service.stopPolling()
        standIn = wanted.map { ($0, makeService($0)) }
        if isUsageEnabled() { standIn?.service.startPolling() }
    }

    /// The default always, its stand-in while usage is on.
    private func refreshAfterWake() {
        defaultService.refreshAfterWake()
        if isUsageEnabled() { standIn?.service.refreshAfterWake() }
    }

    /// Reads fresh credentials, so a login fixed since the last failure is picked up.
    /// The default goes first: connecting it turns the usage switch on, which the stand-in checks.
    func connectAndStartPolling() {
        defaultService.connectAndStartPolling()
        standIn?.service.connectAndStartPolling()
    }

    var isAnyAccountConnected: Bool {
        defaultService.isConnected || standIn?.service.isConnected == true
    }

    /// The default's shared service is stopped directly.
    func stopPolling() {
        standIn?.service.stopPolling()
    }

    /// A resume trigger only acts on a service waiting for Claude Code, so both can get it.
    func handleClaudeResumeTrigger(_ trigger: ClaudeUsageResumeTrigger) {
        defaultService.handleClaudeResumeTrigger(trigger)
        standIn?.service.handleClaudeResumeTrigger(trigger)
    }
}
