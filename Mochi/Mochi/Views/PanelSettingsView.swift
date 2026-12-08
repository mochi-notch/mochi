import SwiftUI

private struct StatusBadge {
    let text: String
    let color: Color
}

enum PanelUsageBadgeState: Equatable {
    case connected
    case setup

    var text: String {
        switch self {
        case .connected:
            String(localized: "Connected")
        case .setup:
            String(localized: "Set Up")
        }
    }

    var color: Color {
        switch self {
        case .connected:
            TerminalColors.green
        case .setup:
            TerminalColors.amber
        }
    }

    static func resolve(
        isClaudeUsageConnected: Bool,
        hasCodexUsageData: Bool
    ) -> PanelUsageBadgeState {
        isClaudeUsageConnected || hasCodexUsageData ? .connected : .setup
    }

}

struct PanelSettingsView: View {
    @Binding private var path: [SettingsScreen]
    private let sessionStore: SessionStore
    @State private var claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
    @State private var geminiHooksStatus = IntegrationCoordinator.shared.installStatus(for: .gemini)
    @State private var geminiHooksEnabled = AppSettings.areHooksEnabled(for: .gemini)
    @State private var codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
    @State private var claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
    @State private var codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
    @State private var areHooksExpanded = false
    @State private var failedAccountKeys: Set<String> = []
    @State private var codexSetup: CodexHookSetup?
    @State private var isCheckingCodex = false
    @State private var codexCheckRevision = 0
    @State private var codexCheckTask: Task<CodexHookSetup, Never>?
    @State private var emotionAnalysisStatus: StatusBadge?
    private var usageConnected: Bool { ClaudeUsageServices.shared.isAnyAccountConnected }

    init(
        path: Binding<[SettingsScreen]> = .constant([]),
        sessionStore: SessionStore? = nil
    ) {
        _path = path
        self.sessionStore = sessionStore ?? .shared
    }

    var body: some View {
        ZStack {
            if path.isEmpty {
                mainSettings
                    .transition(.asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }

            if let screen = path.last {
                ScrollView {
                    subScreen(for: screen)
                }
                .scrollIndicators(.never)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            }
        }
        .animation(MochiMotion.standard, value: path)
        .padding(.horizontal, SettingsLayout.panelHorizontalPadding)
        .padding(.top, SettingsLayout.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            refreshHookStatuses()
            refreshEmotionAnalysisStatus()
        }
        .onChange(of: path) { _, _ in refreshEmotionAnalysisStatus() }
        // The emotion analysis screen saves its key as it closes, after the path has already changed.
        .onChange(of: EmotionAnalysisCredentials.shared.revision) { _, _ in refreshEmotionAnalysisStatus() }
        .task(id: codexCheckRevision) {
            await checkCodexSetup()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if areHooksExpanded { refreshHookStatuses() }
        }
    }

    @ViewBuilder
    private func subScreen(for screen: SettingsScreen) -> some View {
        switch screen {
        case .providerHealth:
            ProviderHealthView()
        case .updates:
            AppUpdatesView()
        case .general:
            SettingsGeneralView()
        case .appearance:
            SettingsAppearanceView()
        case .emotionAnalysis:
            EmotionAnalysisSettingsView()
        case .codexAppearance:
            CodexAppearanceSettingsView()
        case .geminiAppearance:
            VStack(alignment: .leading, spacing: 14) {
                Text("Antigravity / Gemini").panelFont(.title, weight: .semibold)
                Text("Mascot").panelFont(.footnote, weight: .medium)
                CodexPetPickerView(provider: .gemini)
            }
        case .claudeAccount(let id):
            ClaudeAccountSettingsView(accountId: id)
        }
    }

    private var mainSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
                    navigationRow(icon: "gearshape", title: "General", screen: .general)
                    navigationRow(icon: "paintbrush", title: "Appearance", screen: .appearance)
                    Divider().background(MochiFill.separator)
                    integrationsSection
                    Divider().background(MochiFill.separator)
                    aboutSection
                }
            }
            .scrollIndicators(.never)

            Spacer()

            quitSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func navigationRow(icon: String, title: LocalizedStringKey, screen: SettingsScreen) -> some View {
        Button(action: { path.append(screen) }) {
            SettingsRowView(icon: icon, title: title) {
                Image(systemName: "chevron.right")
                    .panelFont(.caption, weight: .semibold)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        }
        .buttonStyle(.plain)
    }

    private var integrationsSection: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Button(action: toggleHooksExpanded) {
                SettingsRowView(assetIcon: "ProvidersBot", title: "Providers") {
                    HStack(spacing: 6) {
                        if !areHooksExpanded {
                            let status = hooksSummaryStatus()
                            statusBadge(status)
                        }
                        Image(systemName: areHooksExpanded ? "chevron.up" : "chevron.down")
                            .panelFont(.caption, weight: .semibold)
                            .foregroundColor(TerminalColors.dimmedText)
                    }
                }
            }
            .buttonStyle(.plain)

            if areHooksExpanded {
                hooksProviderList
            }
            navigationRow(icon: "stethoscope", title: "Provider Health", screen: .providerHealth)

            Button(action: connectUsage) {
                SettingsRowView(icon: "gauge.with.dots.needle.33percent", title: "Usage") {
                    let status = usageStatus()
                    statusBadge(status)
                }
            }
            .buttonStyle(.plain)

            emotionAnalysisRow
        }
    }

    private var hooksProviderList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ClaudeAccountStore.shared.accounts) { account in
                claudeAccountRow(account)
            }
            hookProviderRow(for: .codex, status: codexHooksStatus)
            hookProviderRow(for: .gemini, status: geminiHooksStatus)
            if codexHooksStatus == .installed, codexSetup?.readiness != .approved {
                CodexHookSetupView(
                    setup: codexSetup,
                    isChecking: isCheckingCodex,
                    hasSession: hasCodexSession,
                    recheck: refreshHookStatuses
                )
            }
        }
        .padding(.vertical, SettingsLayout.pickerInset)
        .background(TerminalColors.subtleBackground)
        .cornerRadius(8)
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
            open: provider == .codex ? { path.append(.codexAppearance) } : provider == .gemini ? { path.append(.geminiAppearance) } : nil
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
            open: { path.append(.claudeAccount(id: account.id)) }
        )
    }

    /// Shared layout so every provider's dot, badge, switch and chevron column line up.
    private func providerRow(
        dotColor: Color,
        title: String,
        detail: String?,
        badge: StatusBadge,
        isOn: Bool,
        isAvailable: Bool,
        toggle: @escaping () -> Void,
        open: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: Self.providerDotSize * SettingsLayout.scale, height: Self.providerDotSize * SettingsLayout.scale)

                    HStack(spacing: 4) {
                        Text(title)
                            .foregroundColor(TerminalColors.primaryText)
                        if let detail {
                            Text(detail)
                                .foregroundColor(TerminalColors.secondaryText)
                        }
                    }
                    .panelFont(.footnote)
                    .lineLimit(1)

                    Spacer()

                    statusBadge(badge)

                    // A provider that isn't installed can't be on, whatever the saved preference says.
                    ToggleSwitch(isOn: isOn && isAvailable)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isAvailable)

            Group {
                if let open {
                    Button(action: open) {
                        Image(systemName: "chevron.right")
                            .panelFont(.caption, weight: .semibold)
                            .foregroundColor(TerminalColors.dimmedText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Account settings"))
                    .accessibilityLabel(String(localized: "Account settings"))
                } else {
                    Color.clear
                }
            }
            .frame(width: Self.providerChevronWidth * SettingsLayout.scale)
        }
        .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
        .padding(.vertical, SettingsLayout.pickerOptionVerticalPadding)
    }

    private static let providerDotSize: CGFloat = 8
    private static let providerChevronWidth: CGFloat = 12

    private func toggleMochi(for account: ClaudeAccount) {
        if ClaudeAccountStore.shared.setMochiEnabled(!account.isMochiEnabled, for: account) {
            failedAccountKeys.remove(account.key)
        } else {
            failedAccountKeys.insert(account.key)
        }
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
        claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
    }

    private var emotionAnalysisRow: some View {
        Button(action: { path.append(.emotionAnalysis) }) {
            SettingsRowView(icon: "brain", title: "Emotion Analysis") {
                HStack(spacing: 6) {
                    if let emotionAnalysisStatus {
                        statusBadge(emotionAnalysisStatus)
                    }
                    Image(systemName: "chevron.right")
                        .panelFont(.caption, weight: .semibold)
                        .foregroundColor(TerminalColors.dimmedText)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Button { SetupGuideController.shared.show() } label: {
                SettingsRowView(icon: "sparkles", title: "Setup Guide") {
                    Image(systemName: "arrow.up.right.square")
                }
            }.buttonStyle(.plain)
            navigationRow(icon: "arrow.down.circle", title: "Updates", screen: .updates)
            SettingsRowView(icon: "info.circle", title: "Mochi") {
                Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                    .panelFont(.caption)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        }
    }

    private var quitSection: some View {
        Button(action: {
            NSApplication.shared.terminate(nil)
        }) {
            HStack {
                Image(systemName: "xmark.circle")
                    .panelFont(.headline)
                Text("Quit Mochi")
                    .panelFont(.body, weight: .medium)
            }
            .foregroundColor(TerminalColors.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, SettingsLayout.quitButtonVerticalPadding)
            .padding(.horizontal, SettingsLayout.quitButtonHorizontalPadding)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(TerminalColors.red.opacity(0.1))
                    .padding(.horizontal, -SettingsLayout.quitButtonHorizontalPadding)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func connectUsage() {
        // Codex usage comes from its own service, independently of session hooks.
        Task { await CodexUsageService.shared.refreshFromAPI() }
        if !usageConnected, IntegrationCoordinator.shared.isProviderAvailable(for: .claude) {
            ClaudeUsageServices.shared.connectAndStartPolling()
        }
    }

    private func toggleHooksExpanded() {
        withAnimation(MochiMotion.standard) {
            areHooksExpanded.toggle()
        }
        if areHooksExpanded {
            refreshHookStatuses()
        }
    }

    private func hooksSummaryStatus() -> StatusBadge {
        let states = availableHookStates()

        guard !states.isEmpty else {
            return StatusBadge(text: String(localized: "Unavailable"), color: TerminalColors.amber)
        }

        let enabledStates = states.filter { $0 != .disabled }
        guard !enabledStates.isEmpty else {
            return StatusBadge(text: String(localized: "Off"), color: TerminalColors.dimmedText)
        }

        if enabledStates.contains(.failed) {
            return StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        }

        if codexHooksStatus == .installed, codexSetup?.readiness != .approved {
            return codexSetupBadge(includeProvider: true)
        }

        let installedCount = enabledStates.filter { $0 == .installed }.count
        if installedCount == enabledStates.count {
            return StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        }

        if installedCount > 0 {
            return StatusBadge(text: String(localized: "Partial"), color: TerminalColors.amber)
        }

        return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
    }

    private func availableHookStates() -> [AgentHookInstallStatus] {
        [claudeHooksStatus, codexHooksStatus, geminiHooksStatus].filter { status in
            status != .providerUnavailable
        }
    }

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
            StatusBadge(text: String(localized: "Off"), color: TerminalColors.dimmedText)
        }
    }

    private var hasCodexSession: Bool {
        sessionStore.sortedSessions.contains { $0.provider == .codex }
    }

    private func codexSetupBadge(includeProvider: Bool = false) -> StatusBadge {
        guard let codexSetup else {
            return StatusBadge(text: String(localized: "Checking…"), color: TerminalColors.dimmedText)
        }
        switch codexSetup.readiness {
        case .approved:
            return StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        case .needsApproval:
            return StatusBadge(
                text: includeProvider ? String(localized: "Codex Needs Approval") : String(localized: "Needs Approval"),
                color: TerminalColors.amber
            )
        case .disabled:
            return StatusBadge(text: String(localized: "Disabled in Codex"), color: TerminalColors.amber)
        case .notRegistered:
            return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
        case .unverified:
            return StatusBadge(text: String(localized: "Not Verified"), color: TerminalColors.amber)
        }
    }

    private func checkCodexSetup() async {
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

    private func usageStatus() -> StatusBadge {
        let state = PanelUsageBadgeState.resolve(
            isClaudeUsageConnected: usageConnected,
            hasCodexUsageData: CodexUsageService.shared.hasUsageData
        )
        return StatusBadge(text: state.text, color: state.color)
    }

    private func hooksEnabled(for provider: AgentProvider) -> Bool {
        switch provider {
        case .claude:
            claudeHooksEnabled
        case .codex:
            codexHooksEnabled
        case .gemini:
            geminiHooksEnabled
        }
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
            claudeHooksStatus = status
            ClaudeAccountStore.shared.refresh()
        case .codex:
            codexHooksEnabled = enabled
            codexHooksStatus = status
            codexSetup = nil
            codexCheckRevision += 1
        case .gemini:
            geminiHooksEnabled = enabled
            geminiHooksStatus = status
            if !enabled {
                for session in sessionStore.sortedSessions where session.provider == .gemini {
                    MochiStateMachine.shared.dismissSession(matchingStableId: session.id)
                }
            }
        }
    }

    private func refreshHookStatuses() {
        ProviderVisibility.refresh()
        ClaudeAccountStore.shared.refresh()
        claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
        codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
        codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
        geminiHooksStatus = IntegrationCoordinator.shared.installStatus(for: .gemini)
        geminiHooksEnabled = AppSettings.areHooksEnabled(for: .gemini)
        codexCheckRevision += 1
    }

    private func statusBadge(_ text: String, color: Color) -> some View {
        SettingsStatusBadge(text: text, color: color)
    }

    private func statusBadge(_ status: StatusBadge) -> some View {
        statusBadge(status.text, color: status.color)
    }

    private func refreshEmotionAnalysisStatus() {
        let provider = AppSettings.emotionAnalysisProvider
        if hasStoredApiKey(for: provider) {
            emotionAnalysisStatus = StatusBadge(text: provider.displayName, color: TerminalColors.green)
        } else if provider == .claude,
                  EmotionAnalysisCredentials.shared.claudeSettingsConfig() != nil {
            emotionAnalysisStatus = StatusBadge(text: "Claude Code", color: TerminalColors.green)
        } else {
            emotionAnalysisStatus = StatusBadge(text: String(localized: "No Key"), color: TerminalColors.red)
        }
    }

    private func hasStoredApiKey(for provider: EmotionAnalysisProvider) -> Bool {
        AppSettings.apiKey(for: provider)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
    }

}

#if !MOCHI_CLI_BUILD
#Preview {
    PanelSettingsView()
        .frame(width: 402, height: 400)
        .background(Color.black)
}

#endif
