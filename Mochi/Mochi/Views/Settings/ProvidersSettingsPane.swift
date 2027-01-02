import SwiftUI

private struct StatusBadge {
    let text: String
    let color: Color
}

/// Turns each agent's hooks on or off, and links to its account or mascot settings.
struct ProvidersSettingsPane: View {
    private let sessionStore: SessionStore = .shared
    @State private var navigation = SettingsNavigation.shared
    @State private var geminiHooksStatus = IntegrationCoordinator.shared.installStatus(for: .gemini)
    @State private var codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
    @State private var claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
    @State private var geminiHooksEnabled = AppSettings.areHooksEnabled(for: .gemini)
    @State private var codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
    @State private var failedAccountKeys: Set<String> = []
    @State private var codexSetup: CodexHookSetup?
    @State private var codexNeedsManualSetup = false
    @State private var isCheckingCodex = false
    @State private var codexCheckRevision = 0
    @State private var codexCheckTask: Task<CodexHookSetup, Never>?

    var body: some View {
        Form {
            Section {
                ForEach(ClaudeAccountStore.shared.accounts) { account in
                    claudeAccountRow(account)
                }
                hookProviderRow(for: .codex, status: codexHooksStatus)
                hookProviderRow(for: .gemini, status: geminiHooksStatus)
            } header: {
                Text("Providers")
            }

            if codexNeedsManualSetup, codexHooksStatus != .installed {
                Section(AgentProvider.codex.displayName) {
                    Text("Mochi couldn’t safely edit your Codex settings. In ~/.codex/config.toml, set hooks = true under features, then turn Codex on again.")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if codexHooksStatus == .installed, codexSetup?.readiness != .approved {
                Section(AgentProvider.codex.displayName) {
                    CodexHookSetupView(
                        setup: codexSetup,
                        isChecking: isCheckingCodex,
                        hasSession: hasCodexSession,
                        recheck: refreshHookStatuses
                    )
                    .padding(.vertical, 4)
                }
            }

            if !T3UsageStore.shared.otherPools.isEmpty {
                Section {
                    ForEach(T3UsageStore.shared.otherPools) { t3UsageRow($0) }
                } header: {
                    Text("More from T3 Code")
                } footer: {
                    Text("Shows their usage limits on Home. Mochi never signs in to these accounts.")
                }
            }

            T3RemoteSettingsSection()
        }
        .formStyle(.grouped)
        .onAppear {
            // Closing pops sub-pages, which brings this pane back into a window nobody sees.
            if navigation.isWindowVisible { refreshHookStatuses() }
        }
        .task(id: codexCheckRevision) { await checkCodexSetup() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if navigation.isWindowVisible { refreshHookStatuses() }
        }
        .onChange(of: navigation.activeReopenCount) { _, _ in refreshHookStatuses() }
    }

    // MARK: Rows

    /// Claude, Codex and Gemini have their own rows above, so only the others are listed here.
    private func t3UsageRow(_ pool: UsagePool) -> some View {
        HStack(spacing: 10) {
            UsageLogoView(logo: pool.logo, color: pool.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: pool.name)
                if let detail = Self.t3UsageDetail(pool) {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer()
            Toggle(pool.name, isOn: Binding(
                get: { !T3UsageStore.shared.hiddenDrivers.contains(pool.driver) },
                set: { T3UsageStore.shared.setHidden(!$0, driver: pool.driver) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        }
    }

    private static func t3UsageDetail(_ pool: UsagePool) -> String? {
        pool.accounts.count > 1 ? String(localized: "\(pool.accounts.count) accounts") : pool.accounts.first?.plan
    }

    private func hookProviderRow(for provider: AgentProvider, status: AgentHookInstallStatus) -> some View {
        providerRow(
            dotColor: provider.accentColor,
            title: provider.displayName,
            detail: provider == .gemini ? "Antigravity / Gemini CLI" : nil,
            badge: provider == .codex && status == .installed ? codexSetupBadge() : hookProviderStatus(status),
            isOn: hooksEnabled(for: provider),
            isAvailable: status != .providerUnavailable,
            toggle: { toggleHooks(for: provider) },
            screen: provider == .codex ? .codexAppearance : .geminiAppearance
        )
    }

    /// Each Claude config folder is its own provider entry, like Codex.
    private func claudeAccountRow(_ account: ClaudeAccount) -> some View {
        let isAvailable = FileManager.default.fileExists(atPath: account.directory.path)
        let status: AgentHookInstallStatus = if !isAvailable {
            .providerUnavailable
        } else if failedAccountKeys.contains(account.key) {
            .failed
        } else {
            account.isMochiEnabled ? .installed : .disabled
        }
        return providerRow(
            dotColor: account.color.color,
            title: AgentProvider.claude.displayName,
            detail: ClaudeAccountStore.shared.accounts.count > 1 ? account.name : nil,
            badge: hookProviderStatus(status),
            isOn: account.isMochiEnabled,
            isAvailable: isAvailable,
            toggle: { toggleMochi(for: account) },
            screen: .claudeAccount(id: account.id)
        )
    }

    private func providerRow(
        dotColor: Color,
        title: String,
        detail: String?,
        badge: StatusBadge,
        isOn: Bool,
        isAvailable: Bool,
        toggle: @escaping () -> Void,
        screen: SettingsScreen
    ) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)

            Spacer()

            SettingsStatusBadge(text: badge.text, color: badge.color)

            // A provider that isn't installed can't be on, whatever the saved preference says.
            Toggle(title, isOn: Binding(get: { isOn && isAvailable }, set: { _ in toggle() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!isAvailable)

            Button {
                navigation.path.append(screen)
            } label: {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
                    .frame(width: 16, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Account settings"))
            .accessibilityLabel(String(localized: "Account settings"))
        }
    }

    // MARK: Status

    private func hookProviderStatus(_ status: AgentHookInstallStatus) -> StatusBadge {
        switch status {
        case .installed:
            StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        case .notInstalled:
            StatusBadge(text: String(localized: "Install"), color: TerminalColors.amber)
        case .providerUnavailable:
            StatusBadge(text: String(localized: "Not Found"), color: TerminalColors.amber)
        case .failed:
            StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        case .disabled:
            StatusBadge(text: String(localized: "Off"), color: Color(nsColor: .secondaryLabelColor))
        }
    }

    private func codexSetupBadge() -> StatusBadge {
        guard let codexSetup else {
            return StatusBadge(text: String(localized: "Checking…"), color: Color(nsColor: .secondaryLabelColor))
        }
        switch codexSetup.readiness {
        case .approved:
            return StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        case .needsApproval:
            return StatusBadge(text: String(localized: "Needs Approval"), color: TerminalColors.amber)
        case .disabled:
            return StatusBadge(text: String(localized: "Disabled in Codex"), color: TerminalColors.amber)
        case .notRegistered:
            return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
        case .unverified:
            return StatusBadge(text: String(localized: "Not Verified"), color: TerminalColors.amber)
        }
    }

    private var hasCodexSession: Bool {
        sessionStore.localSessions.contains { $0.provider == .codex }
    }

    private func hooksEnabled(for provider: AgentProvider) -> Bool {
        switch provider {
        case .claude: claudeHooksEnabled
        case .codex: codexHooksEnabled
        case .gemini: geminiHooksEnabled
        }
    }

    // MARK: Actions

    private func toggleMochi(for account: ClaudeAccount) {
        if ClaudeAccountStore.shared.setMochiEnabled(!account.isMochiEnabled, for: account) {
            failedAccountKeys.remove(account.key)
        } else {
            failedAccountKeys.insert(account.key)
        }
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
    }

    private func toggleHooks(for provider: AgentProvider) {
        let requestedEnabled = !hooksEnabled(for: provider)
        let status = IntegrationCoordinator.shared.setHooksEnabled(requestedEnabled, for: provider)
        // Enabling can fail (provider missing, install error), in which case the
        // preference is not persisted — read it back instead of assuming.
        let enabled = AppSettings.areHooksEnabled(for: provider)
        ProviderVisibility.refresh()

        switch provider {
        case .claude:
            claudeHooksEnabled = enabled
            ClaudeAccountStore.shared.refresh()
        case .codex:
            codexHooksEnabled = enabled
            codexHooksStatus = status
            codexNeedsManualSetup = requestedEnabled && status != .installed && CodexHookInstaller.needsManualFeatureFlag()
            codexSetup = nil
            codexCheckRevision += 1
        case .gemini:
            geminiHooksEnabled = enabled
            geminiHooksStatus = status
            if !enabled {
                for session in sessionStore.localSessions where session.provider == .gemini {
                    MochiStateMachine.shared.dismissSession(matchingStableId: session.id)
                }
            }
        }
    }

    private func refreshHookStatuses() {
        ProviderVisibility.refresh()
        ClaudeAccountStore.shared.refreshForSettings()
        codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
        codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
        // A failed switch turns the preference off, so its message has to survive a refresh.
        if codexHooksEnabled { codexNeedsManualSetup = CodexHookInstaller.needsManualFeatureFlag() }
        geminiHooksStatus = IntegrationCoordinator.shared.installStatus(for: .gemini)
        geminiHooksEnabled = AppSettings.areHooksEnabled(for: .gemini)
        codexCheckRevision += 1
    }

    private func checkCodexSetup() async {
        // Nothing to launch for a closed window; reopening it starts a new check.
        guard navigation.isWindowVisible else {
            isCheckingCodex = false
            return
        }
        guard codexHooksStatus == .installed else {
            codexSetup = nil
            isCheckingCodex = false
            return
        }
        isCheckingCodex = true
        let applicationURLs = ["com.openai.codex", "com.openai.chat"].compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        _ = await codexCheckTask?.value
        guard !Task.isCancelled else { return }
        let task = Task.detached(priority: .utility) {
            CodexHookStatusService.check(applicationURLs: applicationURLs)
        }
        codexCheckTask = task
        let result = await task.value
        if codexCheckTask == task { codexCheckTask = nil }
        guard !Task.isCancelled else { return }
        codexSetup = result
        isCheckingCodex = false
    }
}
