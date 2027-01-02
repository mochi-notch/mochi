import SwiftUI

struct ProviderHealthView: View {
    @State private var statuses: [AgentProvider: AgentHookInstallStatus] = [:]
    @State private var setup: CodexHookSetup?
    @State private var checking = false
    @State private var message: String?
    private let store = SessionStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Text("Provider Health").panelFont(.headline, weight: .semibold)
            Text("Activity reflects sessions on this Mac. Providers that come from T3 Code need no setup, so they aren’t listed.")
                .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
            ForEach(AgentProvider.allCases, id: \.self) { provider in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(provider == .gemini ? "Antigravity / Gemini" : provider.displayName)
                            .panelFont(.body, weight: .medium)
                        Spacer()
                        Text(activity(provider)).panelFont(.caption)
                    }
                    Text(detail(provider)).panelFont(.caption)
                        .foregroundStyle(TerminalColors.secondaryText)
                    if statuses[provider] != .providerUnavailable {
                        Button(AppSettings.areHooksEnabled(for: provider) ? "Repair Integration" : "Enable Integration") {
                            let status = IntegrationCoordinator.shared.setHooksEnabled(true, for: provider)
                            statuses[provider] = status
                            message = status == .installed
                                ? "\(provider.displayName) hooks installed. Restart the agent to load them."
                                : "Could not install \(provider.displayName) hooks. Check that its configuration folder is writable, then try again."
                            Task { await refresh() }
                        }.buttonStyle(.bordered).disabled(checking)
                    }
                    if provider == .codex, statuses[provider] == .installed, setup?.readiness != .approved {
                        CodexHookSetupView(setup: setup, isChecking: checking,
                            hasSession: store.localSessions.contains { $0.provider == .codex },
                            recheck: { Task { await refresh() } })
                    }
                }
                Divider()
            }
            if let message { Text(message).panelFont(.caption).textSelection(.enabled) }
            Button(checking ? "Checking…" : "Refresh Status") { Task { await refresh() } }
                .buttonStyle(.bordered).disabled(checking)
        }
        .foregroundStyle(TerminalColors.primaryText)
        .task { await refresh() }
    }

    private func activity(_ provider: AgentProvider) -> String {
        guard statuses[provider] == .installed else {
            switch statuses[provider] {
            case .disabled: return "Off"
            case .providerUnavailable: return "Unavailable"
            case .failed: return "Repair Needed"
            default: return "Setup Needed"
            }
        }
        if provider == .codex, setup?.readiness != .approved { return "Setup Needed" }
        let sessions = store.localSessions.filter { $0.provider == provider }
        if sessions.contains(where: { !$0.pendingQuestions.isEmpty || $0.task == .waiting }) { return "Needs Attention" }
        if sessions.contains(where: \.isProcessing) { return "Working" }
        return sessions.isEmpty ? "Awaiting Session" : "Idle"
    }

    private func detail(_ provider: AgentProvider) -> String {
        switch statuses[provider] {
        case .providerUnavailable: return "Install and open the provider once, then refresh."
        case .disabled: return "Mochi integration is turned off."
        case .failed: return "Hook installation failed. Repair retries without removing your provider settings."
        case .notInstalled: return "Mochi hooks are missing. Enable the integration to install them."
        case .installed:
            if provider == .codex, setup?.readiness != .approved { return "Complete the Codex hook setup below. Mochi never approves hooks for you." }
            return "Hooks installed. If a session is missing, restart the agent; repair if it still does not appear."
        case nil: return "Checking configuration…"
        }
    }

    private func refresh() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        // Off the main thread: finding Claude's folder can mean waiting on a login shell.
        statuses = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map {
                ($0, IntegrationCoordinator.shared.installStatus(for: $0))
            })
        }.value
        if statuses[.codex] == .installed {
            setup = await Task.detached { CodexHookStatusService.check() }.value
        }
    }
}
