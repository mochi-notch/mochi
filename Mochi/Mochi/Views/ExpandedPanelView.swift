import SwiftUI

enum ActivityItem: Identifiable {
    case tool(SessionEvent)
    case assistant(AssistantMessage)

    var id: String {
        switch self {
        case .tool(let event): return "tool-\(event.id.uuidString)"
        case .assistant(let msg): return "assistant-\(msg.id)"
        }
    }

    var timestamp: Date {
        switch self {
        case .tool(let event): return event.timestamp
        case .assistant(let msg): return msg.timestamp
        }
    }
}

struct ExpandedPanelView: View {
    let sessionStore: SessionStore
    let usageService: ClaudeUsageService
    private var antigravityUsage: AntigravityUsageService { .shared }
    let codexUsageService: CodexUsageService
    /// The provider whose ring or usage bar opened the usage page; nil follows the session in view.
    @Binding var usageDetailProvider: AgentProvider?
    /// The Claude account whose ring opened the usage page, which can differ from the session in view.
    let usageDetailClaudeAccountId: String?
    @Binding var showingSessionActivity: Bool
    @Binding var showingUsageDetail: Bool
    @Binding var isActivityCollapsed: Bool
    @Binding var hoveredSessionId: String?
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @AppStorage(AppSettings.showGitBranchAndPullRequestKey) private var showGitBranchAndPullRequest = true
    @AppStorage(AppSettings.mainUsageBarPeriodKey) private var mainUsageBarPeriodRaw = MainUsageBarPeriod.session.rawValue
    @Environment(\.panelScale) private var panelScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Reading it parses each agent's config files, so it's checked on appear rather than per render.
    @State private var hooksInstalled: Bool?
    /// The session the arrow keys are on in the home list.
    @State private var keyboardSessionId: String?
    @State private var taskDraft: String?
    /// Which tab the panel shows.
    var panelTab: PanelTab = .home
    /// Room left at the top for the forest, which NotchContentView draws behind this view.
    var forestClearance: CGFloat = 0
    @Binding var showingFullPlayer: Bool
    /// The full player shows only lyrics (when the track has them).
    @Binding var showingLyrics: Bool
    /// Reports how tall Home's overview really is, so the panel hugs it.
    var onHomeOverviewHeight: (CGFloat) -> Void = { _ in }
    /// The approval card reports its own height, so its exit (re-rendered without the question) never resizes Home.
    var onApprovalHeight: (CGFloat) -> Void = { _ in }
    /// A session asking for permission, shown as the compact approval drop-down.
    var approvalSession: SessionData?
    var onApprovalOpenFeed: () -> Void = {}
    var onApprovalAnswered: () -> Void = {}
    /// "1 of 3" when more than one approval is waiting; nil otherwise.
    var approvalQueuePosition: ApprovalQueuePosition?
    /// Step to the previous (-1) or next (+1) waiting approval.
    var onApprovalStep: (Int) -> Void = { _ in }
    @ObservedObject private var focusTimer = FocusTimer.shared
    @ObservedObject private var music = MusicService.shared
    @ObservedObject private var lyrics = LyricsService.shared

    static let compactHeaderClearance: CGFloat = 0
    static let compactFeedMaxHeight: CGFloat = 320
    static let defaultFeedMaxHeight: CGFloat = 200

    static func feedMaxHeight(mode: ExpandedPanelMode, panelScale: CGFloat) -> CGFloat {
        (mode == .compact ? compactFeedMaxHeight : defaultFeedMaxHeight) * panelScale
    }

    init(
        sessionStore: SessionStore,
        usageService: ClaudeUsageService,
        codexUsageService: CodexUsageService,
        usageDetailProvider: Binding<AgentProvider?>,
        usageDetailClaudeAccountId: String? = nil,
        showingSessionActivity: Binding<Bool>,
        showingUsageDetail: Binding<Bool>,
        isActivityCollapsed: Binding<Bool>,
        hoveredSessionId: Binding<String?>,
        panelTab: PanelTab = .home,
        forestClearance: CGFloat = 0,
        showingFullPlayer: Binding<Bool> = .constant(false),
        showingLyrics: Binding<Bool> = .constant(false),
        onHomeOverviewHeight: @escaping (CGFloat) -> Void = { _ in },
        onApprovalHeight: @escaping (CGFloat) -> Void = { _ in },
        approvalSession: SessionData? = nil,
        approvalQueuePosition: ApprovalQueuePosition? = nil,
        onApprovalStep: @escaping (Int) -> Void = { _ in },
        onApprovalOpenFeed: @escaping () -> Void = {},
        onApprovalAnswered: @escaping () -> Void = {}
    ) {
        self.approvalQueuePosition = approvalQueuePosition
        self.onApprovalStep = onApprovalStep
        self.onHomeOverviewHeight = onHomeOverviewHeight
        self.onApprovalHeight = onApprovalHeight
        self.approvalSession = approvalSession
        self.onApprovalOpenFeed = onApprovalOpenFeed
        self.onApprovalAnswered = onApprovalAnswered
        self.panelTab = panelTab
        self.forestClearance = forestClearance
        _showingFullPlayer = showingFullPlayer
        _showingLyrics = showingLyrics
        self.sessionStore = sessionStore
        self.usageService = usageService
        self.codexUsageService = codexUsageService
        _usageDetailProvider = usageDetailProvider
        self.usageDetailClaudeAccountId = usageDetailClaudeAccountId
        _showingSessionActivity = showingSessionActivity
        _showingUsageDetail = showingUsageDetail
        _isActivityCollapsed = isActivityCollapsed
        _hoveredSessionId = hoveredSessionId
    }

    private var panelMode: ExpandedPanelMode {
        NotchContentView.panelMode(
            showGrassIsland: showGrassIsland,
            isActivityCollapsed: isActivityCollapsed
        )
    }

    private var effectiveSession: SessionData? {
        sessionStore.effectiveSession
    }

    private var hoveredSession: SessionData? {
        guard let hoveredSessionId else { return nil }
        return sessionStore.sortedSessions.first { $0.id == hoveredSessionId }
    }

    private var usageContextSession: SessionData? {
        hoveredSession ?? effectiveSession
    }

    /// The Claude usage for the account being looked at, else the most recently active one.
    private var claudeUsageService: ClaudeUsageService {
        ClaudeUsageServices.shared.service(forSession: usageContextSession) ?? usageService
    }

    /// The Codex usage for the account being looked at, else the most recently active one.
    private var activeCodexUsage: CodexUsageService {
        let accounts = CodexAccountStore.shared
        guard let account = accounts.account(forSession: usageContextSession), !account.isDefault else {
            return codexUsageService
        }
        return accounts.service(for: account)
    }

    private var codexAccountUsages: [UsageDetailView.CodexAccountUsage] {
        let accounts = CodexAccountStore.shared
        return accounts.accounts.map { account in
            UsageDetailView.CodexAccountUsage(
                id: account.id,
                name: account.name,
                color: account.color.color,
                usage: account.isDefault ? codexUsageService : accounts.service(for: account)
            )
        }
    }

    private var visibleCodexAccounts: [UsageDetailView.CodexAccountUsage] {
        let activeId = CodexAccountStore.shared.account(forSession: usageContextSession)?.id
        return CodexAccountBars.visible(codexAccountUsages, activeId: activeId)
    }

    private var claudeAccountUsages: [UsageDetailView.ClaudeAccountUsage] {
        let accounts = ClaudeAccountStore.shared
        return accounts.accounts.filter(\.isMochiEnabled).map { account in
            let usageAccount = accounts.usageAccount(for: account)
            return UsageDetailView.ClaudeAccountUsage(
                id: account.id,
                name: account.name,
                color: account.color.color,
                usage: usageAccount == .default ? usageService : ClaudeUsageServices.shared.service(for: usageAccount),
                cost: ClaudeCostStores.shared.store(for: account)
            )
        }
    }

    private var claudeUsageAccountName: String? {
        ClaudeUsageServices.shared.accountName(forSession: usageContextSession)
    }

    private var usageDetailDefaultProvider: AgentProvider {
        Self.usageDetailDefaultProvider(
            requestedProvider: usageDetailProvider,
            contextSession: usageContextSession,
            lastUsedProvider: AppSettings.lastUsedAgentProvider
        )
    }

    /// Counted like the usage page does: accounts running mochi, else the default store.
    private var hasClaudeCostData: Bool {
        let accounts = claudeAccountUsages
        return accounts.isEmpty
            ? !CostHistoryStore.shared.buckets.isEmpty
            : accounts.contains { $0.cost?.buckets.isEmpty == false }
    }

    private var hasUsageDetailData: Bool {
        usageService.hasUsageData || claudeUsageService.hasUsageData
            || codexUsageService.hasUsageData || CodexAccountStore.shared.hasUsageData || antigravityUsage.hasData
            || hasClaudeCostData || !CostHistoryStore.sharedCodex.buckets.isEmpty
            || !CostHistoryStore.sharedGemini.buckets.isEmpty
    }

    private var state: MochiState {
        effectiveSession?.state ?? .idle
    }

    private var currentSpinnerVerb: String {
        effectiveSession?.currentSpinnerVerb ?? SpinnerVerbs.defaultVerb
    }

    private var showIndicator: Bool {
        state.task == .working || state.task == .compacting || state.task == .waiting
    }

    private var isShowingUsageDetail: Bool {
        showingUsageDetail && panelMode != .islandOnly
    }

    private var hasActivity: Bool {
        guard let session = effectiveSession else { return false }
        return !session.recentEvents.isEmpty ||
               !session.recentAssistantMessages.isEmpty ||
               session.isProcessing ||
               showIndicator ||
               session.lastUserPrompt != nil ||
               session.lastUserPromptHasAttachments
    }

    private var unifiedActivityItems: [ActivityItem] {
        guard let session = effectiveSession else { return [] }
        let toolItems = session.recentEvents.map { ActivityItem.tool($0) }
        let messageItems = session.recentAssistantMessages.map { ActivityItem.assistant($0) }
        return (toolItems + messageItems).sorted { $0.timestamp < $1.timestamp }
    }

    private var shouldShowSessionPicker: Bool {
        sessionStore.listedSessions.count >= 2 && !showingSessionActivity
    }

    private var mainUsageBarPeriod: MainUsageBarPeriod {
        AppSettings.mainUsageBarPeriod(fromRaw: mainUsageBarPeriodRaw)
    }

    private var sharedUsageResetLabelPrefix: String? {
        Self.sharedUsageResetLabelPrefix(
            state: sharedUsageBarState,
            activeSessions: sessionStore.sortedSessions,
            requestedPeriod: mainUsageBarPeriod
        )
    }

    private var sharedUsageBarState: SharedUsageBarState? {
        let activeSessions = sessionStore.sortedSessions
        guard Self.shouldShowSharedUsageBar(
            contextSession: usageContextSession,
            activeSessions: activeSessions
        ) else {
            return nil
        }

        if activeSessions.isEmpty {
            return .noActiveSession
        }

        let includesClaude = Self.includesClaudeUsage(activeSessions: activeSessions)
        let includesCodex = Self.includesCodexUsage(activeSessions: activeSessions)
        let period = mainUsageBarPeriod

        let claudeService = claudeUsageService
        let claudePeriod = Self.effectiveMainUsagePeriod(
            for: period,
            sessionUsage: claudeService.currentUsage,
            weeklyUsage: claudeService.currentWeeklyUsage
        )
        let claude = includesClaude ? SharedUsageBarState(
            provider: .claude,
            usage: Self.mainUsage(for: claudePeriod, sessionUsage: claudeService.currentUsage, weeklyUsage: claudeService.currentWeeklyUsage),
            isUsingExtraUsage: Self.mainUsageIsUsingExtraUsage(for: claudePeriod, isUsingExtraUsage: claudeService.isUsingExtraUsage),
            isFastMode: Self.claudeIsFastMode(activeSessions: activeSessions),
            isLoading: claudeService.isLoading,
            error: claudeService.error,
            statusMessage: claudeService.statusMessage,
            isStale: Self.mainUsageIsStale(
                for: claudePeriod,
                isUsageStale: claudeService.isUsageStale,
                isWeeklyUsageHeldOver: claudeService.isWeeklyUsageHeldOver
            ),
            recoveryAction: claudeService.recoveryAction,
            accountName: claudeUsageAccountName,
            period: claudePeriod
        ) : nil

        let codexPeriod = Self.effectiveMainUsagePeriod(
            for: period,
            sessionUsage: activeCodexUsage.currentUsage,
            weeklyUsage: activeCodexUsage.currentWeeklyUsage
        )
        let codex = includesCodex ? SharedUsageBarState(
            provider: .codex,
            usage: Self.mainUsage(
                for: codexPeriod,
                sessionUsage: activeCodexUsage.currentUsage,
                weeklyUsage: activeCodexUsage.currentWeeklyUsage
            ),
            isUsingExtraUsage: false,
            isLoading: false,
            error: nil,
            statusMessage: activeCodexUsage.hasUnlimitedCredits && activeCodexUsage.displayUsage == nil
                ? String(localized: "No spending cap") : nil,
            isStale: activeCodexUsage.isUsageStale,
            recoveryAction: .none,
            accountName: CodexAccountStore.shared.accountName(forSession: usageContextSession),
            period: codexPeriod
        ) : nil

        return Self.sharedUsageBarState(
            contextSession: usageContextSession,
            claude: claude,
            codex: codex,
            gemini: activeSessions.contains { $0.provider == .gemini } ? pinnedGeminiUsageState : nil,
            lastUsedProvider: AppSettings.lastUsedAgentProvider,
            claudeUsageEnabled: claudeUsageService.isUsageEnabled
        )
    }

    private var primaryContentTransition: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: PanelSwapTransitionModifier(blur: 10, opacity: 0, xOffset: -18),
                identity: .identity
            )
            .animation(.easeOut(duration: 0.22).delay(0.04)),
            removal: .modifier(
                active: PanelSwapTransitionModifier(blur: 8, opacity: 0, xOffset: -10),
                identity: .identity
            )
            .animation(.easeIn(duration: 0.14))
        )
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if panelTab == .home {
                    homeContent(geometry: geometry)
                        .transition(primaryContentTransition)
                }

                if panelTab == .files {
                    FileShelfView()
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .transition(reduceMotion ? .identity : primaryContentTransition)
                }

                if panelTab == .calendar {
                    CalendarTabView()
                        .transition(reduceMotion ? .identity : primaryContentTransition)
                }

                if panelTab == .tasks {
                    TasksTabView(draft: $taskDraft)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .transition(reduceMotion ? .identity : primaryContentTransition)
                }
            }
        }
        .animation(MochiMotion.standard, value: showingUsageDetail)
        .animation(MochiMotion.standard, value: shouldShowSessionPicker)
        .animation(reduceMotion ? nil : MochiMotion.standard, value: panelTab)
        .animation(MochiMotion.standard, value: showingSessionActivity)
        .animation(MochiMotion.panel, value: showingFullPlayer)
    }

    @ViewBuilder
    private func headerClearanceSpacer(geometry: GeometryProxy) -> some View {
        switch panelMode {
        case .full:
            Spacer()
                .frame(height: geometry.size.height * 0.3)
                .allowsHitTesting(false)
        case .compact:
            Spacer()
                .frame(height: Self.compactHeaderClearance)
                .allowsHitTesting(false)
        case .islandOnly:
            Spacer()
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func sessionPickerContent(geometry: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerClearanceSpacer(geometry: geometry)

            VStack(alignment: .leading, spacing: 0) {
                if panelMode != .islandOnly {
                    if panelMode != .compact {
                        Divider().background(MochiFill.separator)
                    }

                    SessionListView(
                        sessions: sessionStore.listedSessions,
                        titleForSession: { session in
                            sessionStore.displayTitle(for: session)
                        },
                        selectedSessionId: sessionStore.selectedSessionId,
                        hoveredSessionId: $hoveredSessionId,
                        onSelectSession: { sessionId in
                            if let session = sessionStore.selectSession(matchingStableId: sessionId) {
                                TerminalJumpService.shared.jump(to: session)
                            }
                            showingSessionActivity = true
                        },
                        onDeleteSession: { sessionId in
                            MochiStateMachine.shared.dismissSession(matchingStableId: sessionId)
                        }
                    )
                }

                Spacer()
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func usageDetailContent(geometry: GeometryProxy) -> some View {
        let headerClearance: CGFloat = switch panelMode {
        case .full: geometry.size.height * 0.3
        case .compact: Self.compactHeaderClearance
        case .islandOnly: 8
        }
        VStack(spacing: 0) {
            Spacer()
                .frame(height: headerClearance)
                .allowsHitTesting(false)

            UsageDetailView(
                claudeUsage: usageService,
                codexUsage: codexUsageService,
                costStore: CostHistoryStore.shared,
                codexCostStore: CostHistoryStore.sharedCodex,
                geminiCostStore: CostHistoryStore.sharedGemini,
                defaultProvider: usageDetailDefaultProvider,
                claudeAccounts: claudeAccountUsages,
                // Opens on the account whose ring or usage bar led here.
                initialClaudeAccountId: usageDetailClaudeAccountId
                    ?? ClaudeUsageServices.shared.account(forSession: usageContextSession)?.id,
                codexAccounts: codexAccountUsages
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func activityContent(geometry: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerClearanceSpacer(geometry: geometry)

            VStack(alignment: .leading, spacing: 0) {
                if hasActivity {
                    if panelMode != .compact {
                        Divider().background(MochiFill.separator)
                    }
                    activitySection
                } else if panelMode != .islandOnly {
                    Spacer()
                    emptyState
                }

                if panelMode != .islandOnly {
                    Spacer()
                }

                if showIndicator && panelMode != .islandOnly {
                    WorkingIndicatorView(
                        state: state,
                        workingVerb: currentSpinnerVerb,
                        workingSince: effectiveSession?.promptSubmitTime,
                        color: effectiveSession?.provider.accentColor ?? TerminalColors.claudeOrange
                    )
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func hasUnlimitedUsage(provider: AgentProvider) -> Bool {
        switch provider {
        case .codex: activeCodexUsage.hasUnlimitedCredits
        case .claude, .gemini: false
        }
    }

    /// Claude Code usage, shown whether or not a Claude session is active.
    private var pinnedClaudeUsageState: SharedUsageBarState {
        let service = claudeUsageService
        let period = Self.effectiveMainUsagePeriod(
            for: mainUsageBarPeriod,
            sessionUsage: service.currentUsage,
            weeklyUsage: service.currentWeeklyUsage
        )
        return SharedUsageBarState(
            provider: .claude,
            usage: Self.mainUsage(for: period, sessionUsage: service.currentUsage, weeklyUsage: service.currentWeeklyUsage),
            isUsingExtraUsage: Self.mainUsageIsUsingExtraUsage(for: period, isUsingExtraUsage: service.isUsingExtraUsage),
            isFastMode: Self.claudeIsFastMode(activeSessions: sessionStore.sortedSessions),
            isLoading: service.isLoading,
            error: service.error,
            statusMessage: service.statusMessage,
            isStale: Self.mainUsageIsStale(
                for: period,
                isUsageStale: service.isUsageStale,
                isWeeklyUsageHeldOver: service.isWeeklyUsageHeldOver
            ),
            recoveryAction: service.recoveryAction,
            labelOverride: String(localized: "Claude Code"),
            accountName: claudeUsageAccountName,
            period: period
        )
    }

    /// ChatGPT (Codex) usage, shown whether or not a Codex session is active.
    private var pinnedChatGPTUsageState: SharedUsageBarState {
        let period = Self.effectiveMainUsagePeriod(
            for: mainUsageBarPeriod,
            sessionUsage: activeCodexUsage.currentUsage,
            weeklyUsage: activeCodexUsage.currentWeeklyUsage
        )
        return SharedUsageBarState(
            provider: .codex,
            usage: Self.mainUsage(
                for: period,
                sessionUsage: activeCodexUsage.currentUsage,
                weeklyUsage: activeCodexUsage.currentWeeklyUsage
            ),
            isUsingExtraUsage: false,
            isLoading: false,
            error: nil,
            statusMessage: activeCodexUsage.hasUnlimitedCredits && activeCodexUsage.displayUsage == nil
                ? String(localized: "No spending cap") : nil,
            isStale: activeCodexUsage.isUsageStale,
            recoveryAction: .none,
            labelOverride: String(localized: "ChatGPT"),
            accountName: CodexAccountStore.shared.accountName(forSession: usageContextSession),
            period: period
        )
    }

    private var pinnedGeminiUsageState: SharedUsageBarState {
        let effectivePeriod = Self.effectiveMainUsagePeriod(
            for: mainUsageBarPeriod,
            sessionUsage: antigravityUsage.sessionUsage,
            weeklyUsage: antigravityUsage.weeklyUsage
        )
        let selectedUsage = Self.mainUsage(
            for: effectivePeriod,
            sessionUsage: antigravityUsage.sessionUsage,
            weeklyUsage: antigravityUsage.weeklyUsage
        ) ?? antigravityUsage.primaryUsage
        return SharedUsageBarState(
            provider: .gemini,
            usage: selectedUsage,
            isUsingExtraUsage: false,
            isLoading: false,
            error: nil,
            statusMessage: antigravityUsage.hasData ? nil : "Run agy to sync usage",
            isStale: antigravityUsage.isStale,
            recoveryAction: .none,
            labelOverride: selectedUsage == nil ? antigravityUsage.primaryLabel : nil,
            period: effectivePeriod
        )
    }

    /// Both usage bars, Claude Code on top and ChatGPT right under it.
    @ViewBuilder
    private var sharedUsageBar: some View {
        VStack(spacing: 6) {
            usageBar(for: pinnedClaudeUsageState)
            usageBar(for: pinnedChatGPTUsageState)
            if antigravityUsage.hasData { usageBar(for: pinnedGeminiUsageState) }
        }
    }

    @ViewBuilder
    private func usageBar(for state: SharedUsageBarState, isCrowded: Bool = false) -> some View {
        let sharedUsageResetLabelPrefix = Self.sharedUsageResetLabelPrefix(
            state: state,
            activeSessions: sessionStore.sortedSessions,
            requestedPeriod: mainUsageBarPeriod
        )
        Group {
            UsageBarView(
                usage: state.usage,
                hasUnlimitedCredits: state.isProviderSpecific && hasUnlimitedUsage(provider: state.provider),
                unlimitedLabel: String(localized: "No spending cap"),
                isUsingExtraUsage: state.isUsingExtraUsage,
                isFastMode: state.isFastMode,
                isLoading: state.isLoading,
                error: state.error,
                statusMessage: state.statusMessage,
                isStale: state.isStale,
                recoveryAction: state.recoveryAction,
                label: state.label,
                resetLabelPrefix: sharedUsageResetLabelPrefix,
                compact: !shouldShowSessionPicker && panelMode == .islandOnly,
                isEnabled: state.isProviderSpecific
                    ? Self.sharedUsageBarIsEnabled(provider: state.provider, appUsageEnabled: claudeUsageService.isUsageEnabled)
                    : true,
                onConnect: state.provider == .claude && state.isProviderSpecific ? {
                    ClaudeUsageServices.shared.connectAndStartPolling()
                } : nil,
                onRetry: state.provider == .claude && state.isProviderSpecific ? { claudeUsageService.retryNow() } : nil,
                onOpenDetail: hasUsageDetailData ? { openUsageDetail(for: state.provider) } : nil,
                tint: state.provider.accentColor,
                logo: state.provider == .codex ? .codex : (state.provider == .gemini ? .gemini : .claude),
                isCrowded: isCrowded
            )
            .help(state.provider == .gemini ? "Gemini / Antigravity usage" : (state.provider == .codex ? String(localized: "ChatGPT / Codex usage") : String(localized: "Claude Code usage")))
        }
    }

    private func openUsageDetail(for provider: AgentProvider) {
        withAnimation(MochiMotion.panel) {
            isActivityCollapsed = false
            usageDetailProvider = provider
            showingUsageDetail = true
        }
    }

    static func questionResponseHint(for session: SessionData?) -> String? {
        guard session?.provider == .codex else { return nil }
        return String(localized: "Reply directly in the Codex app or CLI")
    }

    static func usageDetailDefaultProvider(
        requestedProvider: AgentProvider?,
        contextSession: SessionData?,
        lastUsedProvider: AgentProvider
    ) -> AgentProvider {
        requestedProvider ?? contextSession?.provider ?? lastUsedProvider
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if panelMode != .islandOnly {
                let activityItems = unifiedActivityItems
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if let session = effectiveSession {
                            MorphingText(
                                text: sessionStore.displaySessionLabel(for: session),
                                fontSize: 11,
                                fontWeight: .medium,
                                color: TerminalColors.secondaryText
                            )
                            .layoutPriority(1)
                            if showGitBranchAndPullRequest, let branch = session.gitBranch {
                                GitBranchLabel(branch: branch)
                                if let pullRequest = session.gitPullRequest {
                                    GitPullRequestLabel(pullRequest: pullRequest)
                                        .layoutPriority(1)
                                }
                            }
                        }

                        Spacer()

                        if let session = effectiveSession, let contextTokens = session.contextTokens {
                            ContextUsageRing(
                                usage: ContextUsage(usedTokens: contextTokens, windowTokens: session.contextWindowTokens)
                            )
                        }

                        if let session = effectiveSession, let mode = session.currentModeDisplay {
                            ModeBadgeView(mode: mode, rawMode: session.permissionMode)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 0) {
                                if effectiveSession?.lastUserPrompt != nil ||
                                    effectiveSession?.lastUserPromptHasAttachments == true {
                                    UserPromptBubbleView(
                                        text: effectiveSession?.lastUserPrompt,
                                        hasOtherAttachments: effectiveSession?.lastUserPromptHasOtherAttachments == true,
                                        imageAttachments: effectiveSession?.lastUserPromptImageAttachments ?? []
                                    )
                                    .padding(.bottom, 8)
                                }

                                ForEach(activityItems) { item in
                                    switch item {
                                    case .tool(let event):
                                        ActivityRowView(event: event)
                                            .id(item.id)
                                    case .assistant(let message):
                                        AssistantTextRowView(message: message) { isExpanded in
                                            scrollActivityItem(
                                                item.id,
                                                expanded: isExpanded,
                                                proxy: proxy
                                            )
                                        }
                                            .id(item.id)
                                    }
                                }

                                let questions = effectiveSession?.pendingQuestions ?? []
                                if !questions.isEmpty {
                                    let questionProvider = effectiveSession?.provider ?? .claude
                                    // Read while drawing, so an answer always goes to the request that was on screen.
                                    let requestId = effectiveSession?.pendingQuestionResponseContext?.requestId
                                    let submitAnswers: (([Int: Int], [Int: String]) -> Bool)? =
                                        requestId == nil ? nil : { selectedOptionIndexesByQuestion, customAnswersByQuestion in
                                            guard let requestId, let sessionKey = effectiveSession?.sessionKey else { return false }
                                            return sessionStore.answerPendingQuestions(
                                                in: sessionKey,
                                                requestId: requestId,
                                                selectedOptionIndexesByQuestion: selectedOptionIndexesByQuestion,
                                                customAnswersByQuestion: customAnswersByQuestion
                                            )
                                        }
                                    QuestionPromptView(
                                        questions: questions,
                                        provider: questionProvider,
                                        responseHint: Self.questionResponseHint(for: effectiveSession),
                                        onSubmitAnswers: submitAnswers
                                    )
                                    // A new request starts fresh, even when it asks the same thing.
                                    .id(requestId)
                                    .id("question-prompt")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: Self.feedMaxHeight(mode: panelMode, panelScale: panelScale))
                        .onAppear {
                            if effectiveSession?.pendingQuestions.isEmpty == false {
                                scrollToQuestionPrompt(proxy: proxy)
                            } else if let lastItem = activityItems.last {
                                proxy.scrollTo(lastItem.id, anchor: .bottom)
                            }
                        }
                        .onChange(of: activityItems.last?.id) { _, newId in
                            if let id = newId {
                                withAnimation(MochiMotion.quick) {
                                    proxy.scrollTo(id, anchor: .bottom)
                                }
                            }
                        }
                        .onChange(of: effectiveSession?.pendingQuestions.count) { _, count in
                            if let count, count > 0 {
                                scrollToQuestionPrompt(proxy: proxy)
                            }
                        }
                    }

                }
                .transition(.opacity)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            // onAppear runs before the first frame, so this is set by the time anything draws.
            if let hooksInstalled {
                let title = hooksInstalled ? String(localized: "Waiting for activity") : String(localized: "Hooks not installed")
                let subtitle = hooksInstalled
                    ? String(localized: "Start a connected agent to begin tracking")
                    : String(localized: "Open Settings to connect an agent")

                MorphingText(
                    text: title,
                    fontSize: 14,
                    fontWeight: .medium,
                    color: TerminalColors.secondaryText,
                    alignment: .center
                )
                MorphingText(
                    text: subtitle,
                    fontSize: 12,
                    color: TerminalColors.dimmedText,
                    alignment: .center,
                    lineLimit: 2
                )
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear(perform: refreshHooksInstalled)
        // Forget it while hidden, so the next appearance doesn't morph from a stale title.
        .onDisappear { hooksInstalled = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshHooksInstalled()
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiLaunchHookInstallDidFinish)) { _ in
            refreshHooksInstalled()
        }
    }

    // MARK: - Home

    private var showsSessionFeed: Bool {
        showingSessionActivity && effectiveSession != nil
    }

    @ViewBuilder
    private func homeContent(geometry: GeometryProxy) -> some View {
        if let approvalSession, !approvalSession.pendingQuestions.isEmpty {
            approvalOverview(approvalSession)
        } else if isShowingUsageDetail {
            usageDetailContent(geometry: geometry)
        } else if showsSessionFeed {
            homeSessionFeed
        } else {
            homeOverview
        }
    }

    /// Usage for each connected agent side by side, with a bar for each Codex account.
    private var connectedUsageBars: some View {
        let showsCodex = ProviderVisibility.isShown(.codex)
        let showsClaude = ProviderVisibility.isShown(.claude) || !showsCodex
        let showsGemini = antigravityUsage.hasData || sessionStore.localSessions.contains { $0.provider == .gemini }
        let codexAccounts = showsCodex && CodexAccountStore.shared.showsAccountNames ? visibleCodexAccounts : []
        let count = (showsClaude ? 1 : 0) + (showsCodex ? max(codexAccounts.count, 1) : 0) + (showsGemini ? 1 : 0)
        let isCrowded = count > 3
        return HStack(alignment: .top, spacing: isCrowded ? 12 : 14) {
            if showsClaude {
                usageBar(for: pinnedClaudeUsageState, isCrowded: isCrowded)
            }
            if showsCodex {
                if codexAccounts.isEmpty {
                    usageBar(for: pinnedChatGPTUsageState, isCrowded: isCrowded)
                } else {
                    ForEach(codexAccounts, id: \.id) { codexAccountBar($0, isCrowded: isCrowded) }
                }
            }
            if showsGemini {
                usageBar(for: pinnedGeminiUsageState, isCrowded: isCrowded)
            }
        }
    }

    /// The same bar as every other agent, in the account's own color. Its name shows on hover.
    private func codexAccountBar(_ account: UsageDetailView.CodexAccountUsage, isCrowded: Bool) -> some View {
        let service = account.usage
        let period = Self.effectiveMainUsagePeriod(
            for: mainUsageBarPeriod,
            sessionUsage: service.currentUsage,
            weeklyUsage: service.currentWeeklyUsage
        )
        let usage = Self.mainUsage(
            for: period,
            sessionUsage: service.currentUsage,
            weeklyUsage: service.currentWeeklyUsage
        )
        let resetTime = usage?.formattedResetTime
        return UsageBarView(
            usage: usage,
            hasUnlimitedCredits: service.hasUnlimitedCredits,
            unlimitedLabel: isCrowded ? "∞" : String(localized: "No spending cap"),
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: service.isUsageStale,
            recoveryAction: .none,
            label: account.name,
            isEnabled: true,
            onOpenDetail: hasUsageDetailData ? { openUsageDetail(for: .codex) } : nil,
            tint: account.color,
            logo: .codex,
            isCrowded: isCrowded
        )
        .help(resetTime.map { String(localized: "\(account.name) resets in \($0)") } ?? account.name)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(account.name)
    }

    private var forestSpacer: some View {
        Spacer()
            .frame(height: forestClearance)
            .allowsHitTesting(false)
    }

    /// What a hover shows: the forest, one row per session, both usage bars, then music.
    private var homeOverview: some View {
        VStack(alignment: .leading, spacing: 0) {
            forestSpacer

            VStack(alignment: .leading, spacing: HomeLayout.sectionSpacing) {
                if !isShowingLyrics {
                    homeOverviewAgents
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if music.track != nil {
                    if !isShowingLyrics {
                        Rectangle()
                            .fill(MochiFill.separator)
                            .frame(height: 1)
                            .transition(.opacity)
                    }

                    if showingFullPlayer {
                        MusicPanelView(
                            isLyricsExpanded: isShowingLyrics,
                            onToggleLyrics: { setShowingLyrics(!isShowingLyrics) },
                            onCollapse: { showingFullPlayer = false }
                        )
                        .frame(
                            height: (isShowingLyrics ? HomeLayout.lyricsHeight : HomeLayout.fullPlayerHeight) * panelScale,
                            alignment: .top
                        )
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        MusicStripView(onExpand: { showingFullPlayer = true })
                            .frame(height: HomeLayout.musicStripHeight * panelScale)
                            .padding(.top, HomeLayout.musicStripTopInset * panelScale)
                            .transition(.liveActivitySwap(reduceMotion: reduceMotion))
                    }
                }
            }
            .padding(.top, HomeLayout.topPadding * panelScale)
            .padding(.horizontal, 12)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: HomeOverviewHeightKey.self, value: proxy.size.height)
                }
            )

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onPreferenceChange(HomeOverviewHeightKey.self) { height in
            onHomeOverviewHeight(forestClearance + height)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiPanelKeyCommand)) { notification in
            guard let command = notification.object as? PanelKeyCommand else { return }
            handleHomeKeyCommand(command)
        }
        .onChange(of: panelTab) { _, _ in keyboardSessionId = nil }
        .onChange(of: sessionStore.sortedSessions.isEmpty) { _, isEmpty in
            if isEmpty { keyboardSessionId = nil }
        }
    }

    /// Lyrics only, no sessions or usage. NotchContentView works out the same thing for the panel height.
    private var isShowingLyrics: Bool {
        LyricsPresentation.isShowing(
            fullPlayer: showingFullPlayer,
            lyricsRequested: showingLyrics,
            hasTrack: music.track != nil,
            state: lyrics.state
        )
    }

    private func setShowingLyrics(_ show: Bool) {
        withAnimation(LyricsPresentation.animation(opening: show, reduceMotion: reduceMotion)) {
            showingLyrics = show
        }
    }

    /// The timer, the session rows and the usage bars: everything on Home above the music.
    private var homeOverviewAgents: some View {
        VStack(alignment: .leading, spacing: HomeLayout.sectionSpacing) {
            if focusTimer.isVisible {
                HomeTimerRow(timer: focusTimer)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            let sessions = sessionStore.listedSessions
            if sessions.isEmpty {
                homeEmptyState
            } else {
                ScrollViewReader { listProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(sessions, id: \.id) { session in
                            HomeSessionRow(
                                session: session,
                                title: sessionStore.displayTitle(for: session),
                                onOpen: { openSessionFeed(session) },
                                onJump: { TerminalJumpService.shared.jump(to: session) },
                                onDismiss: { MochiStateMachine.shared.dismissSession(matchingStableId: session.id) },
                                isKeyboardHighlighted: keyboardSessionId == session.id
                            )
                            .id(session.id)
                        }
                    }
                }
                .onChange(of: keyboardSessionId) { _, id in
                    if let id { listProxy.scrollTo(id) }
                }
                }
                .frame(height: HomeLayout.sessionListHeight(sessionCount: sessions.count) * panelScale)
            }

            connectedUsageBars
        }
    }

    /// Arrow keys walk the home session list; Return opens the highlighted session.
    private func handleHomeKeyCommand(_ command: PanelKeyCommand) {
        guard panelTab == .home, !showingSessionActivity, !showingUsageDetail,
              approvalSession == nil, !isShowingLyrics else { return }
        let sessions = sessionStore.listedSessions
        guard !sessions.isEmpty else { return }
        let current = keyboardSessionId.flatMap { id in sessions.firstIndex { $0.id == id } }
        switch command {
        case .move(.down):
            keyboardSessionId = sessions[current.map { min($0 + 1, sessions.count - 1) } ?? 0].id
        case .move(.up):
            keyboardSessionId = sessions[current.map { max($0 - 1, 0) } ?? 0].id
        case .activate:
            if let current {
                openSessionFeed(sessions[current])
                keyboardSessionId = nil
            }
        default:
            break
        }
    }

    /// The approval drop-down: no forest, just the request and the answers.
    private func approvalOverview(_ session: SessionData) -> some View {
        // Read while drawing, so an answer always goes to the request that was on screen.
        let requestId = session.pendingQuestionResponseContext?.requestId
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6 * panelScale) {
                if let approvalQueuePosition {
                    ApprovalQueueStepper(position: approvalQueuePosition, onStep: onApprovalStep)
                }
                ApprovalPeekView(
                    session: session,
                    canAnswerHere: session.pendingQuestionResponseContext?.kind == .permissionRequest,
                    onAnswer: { index in
                        guard let requestId else { return }
                        _ = sessionStore.answerPendingQuestions(
                            in: session.sessionKey,
                            requestId: requestId,
                            selectedOptionIndexesByQuestion: [0: index]
                        )
                        onApprovalAnswered()
                    },
                    onOpenFeed: onApprovalOpenFeed
                )
                // A different request gets a fresh card, so stepping never carries hover or focus over.
                .id(requestId ?? session.id)
            }
            .padding(.top, HomeLayout.topPadding * panelScale)
            .padding(.horizontal, 14)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: HomeOverviewHeightKey.self, value: proxy.size.height)
                }
            )

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onPreferenceChange(HomeOverviewHeightKey.self) { height in
            onApprovalHeight(height)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// A clicked session: its scrollable feed takes the place of the session rows and the music.
    private var homeSessionFeed: some View {
        VStack(alignment: .leading, spacing: 0) {
            forestSpacer

            VStack(alignment: .leading, spacing: 0) {
                activitySection

                Spacer(minLength: 0)

                if showIndicator {
                    WorkingIndicatorView(
                        state: state,
                        workingVerb: currentSpinnerVerb,
                        workingSince: effectiveSession?.promptSubmitTime,
                        color: effectiveSession?.provider.accentColor ?? TerminalColors.claudeOrange
                    )
                }

                connectedUsageBars
                .padding(.top, 6)
                .padding(.bottom, 5)
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var homeEmptyState: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("No agents running")
                .foregroundColor(TerminalColors.secondaryText)
                .panelFont(.headline, weight: .medium)
            Text("Start Claude Code, Codex, or Gemini CLI and it shows up here.")
                .foregroundColor(TerminalColors.dimmedText)
                .panelFont(.footnote)
        }
        .frame(maxWidth: .infinity, minHeight: HomeLayout.emptyStateHeight * panelScale, alignment: .leading)
    }

    private func openSessionFeed(_ session: SessionData) {
        sessionStore.selectSession(matchingStableId: session.id)
        withAnimation(MochiMotion.panel) {
            showingFullPlayer = false
            showingSessionActivity = true
        }
    }

    private func refreshHooksInstalled() {
        hooksInstalled = IntegrationCoordinator.shared.hasAnyInstalledHooks()
    }

    private func scrollActivityItem(_ id: String, expanded: Bool, proxy: ScrollViewProxy) {
        Task { @MainActor in
            await Task.yield()
            let anchor: UnitPoint = expanded ? .top : .bottom
            withAnimation(MochiMotion.standard) {
                proxy.scrollTo(id, anchor: anchor)
            }
        }
    }

    private func scrollToQuestionPrompt(proxy: ScrollViewProxy) {
        Task { @MainActor in
            await Task.yield()
            withAnimation(MochiMotion.quick) {
                proxy.scrollTo("question-prompt", anchor: .bottom)
            }
        }
    }
}

private struct HomeOverviewHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
