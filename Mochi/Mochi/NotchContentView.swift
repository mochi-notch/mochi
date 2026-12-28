import SwiftUI

private let cornerRadiusInsets = (
    opened: (top: CGFloat(19), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(14))
)

private enum SpriteHandoffTiming {
    static let expandAnimationDuration = 0.2
    static let collapseAnimationDuration = 0.16
    static let cleanupBufferDuration = 0.02
    // Must end within the expand cleanup delay, which is when the hidden header sprite pauses.
    static let headerSpriteFadeOutDelay = 0.05
    static let headerSpriteFadeOutDuration = 0.14
    static let headerSpriteFadeInDuration = 0.16

    static func animationDuration(for expanded: Bool) -> Double {
        expanded ? expandAnimationDuration : collapseAnimationDuration
    }

    static func cleanupDelay(for expanded: Bool) -> Duration {
        let totalMilliseconds = Int(((animationDuration(for: expanded) + cleanupBufferDuration) * 1000).rounded())
        return .milliseconds(totalMilliseconds)
    }
}

struct NotchContentView: View {
    private enum NotchSide {
        case left, right
    }

    private struct SpriteHandoff {
        enum Direction {
            case expanding
            case collapsing
        }

        let direction: Direction
        let sessionId: String
        let keepsGrassIslandRendered: Bool
    }

    struct HeaderSpriteContent: Equatable {
        let state: MochiState
        let mirrorSeed: String
        let startedAt: Date
        let repeatsAnimation: Bool
        let scale: CGFloat
        let xOffset: CGFloat
        let idleSince: Date?

        init(
            state: MochiState,
            mirrorSeed: String,
            startedAt: Date = SpriteAnimationPhase.sharedLoopAnchor,
            repeatsAnimation: Bool = true,
            scale: CGFloat = 1,
            xOffset: CGFloat = 0,
            idleSince: Date? = nil
        ) {
            self.state = state
            self.mirrorSeed = mirrorSeed
            self.startedAt = startedAt
            self.repeatsAnimation = repeatsAnimation
            self.scale = scale
            self.xOffset = xOffset
            self.idleSince = idleSince
        }
    }

    var stateMachine: MochiStateMachine = .shared
    var panelManager: NotchPanelManager = .shared
    var usageService: ClaudeUsageService = .shared
    var codexUsageService: CodexUsageService = .shared
    var haptics: HapticService = .shared
    var animationVisibility: AnimationVisibility = .shared
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    @Namespace private var liveActivityNamespace
    @AppStorage(AppSettings.notchLeftContentKey) private var leftContentRaw = NotchSlotContent.ring.rawValue
    @AppStorage(AppSettings.notchRightContentKey) private var rightContentRaw = NotchSlotContent.latest.rawValue
    @State private var panelTab: PanelTab = .home
    @ObservedObject private var music = MusicService.shared
    @State private var showingFullPlayer = false
    /// The full player asked to show only lyrics. Only takes effect while the track has them.
    @State private var showingLyrics = false
    @ObservedObject private var lyrics = LyricsService.shared
    @AppStorage(MochiPreferences.showVolumeInNotchKey) private var showVolumeInNotch = true
    @AppStorage(MochiPreferences.showMusicInNotchKey) private var showMusicInNotch = true
    @AppStorage(MochiPreferences.showTimerInNotchKey) private var showTimerInNotch = true
    @AppStorage(MochiPreferences.showBatteryInNotchKey) private var showBatteryInNotch = true
    @AppStorage(MochiPreferences.showApprovalInNotchKey) private var showApprovalInNotch = true
    @AppStorage(MochiPreferences.glassStrengthKey) private var glassStrength = MochiPreferences.defaultGlassStrength
    @ObservedObject private var focusTimer = FocusTimer.shared
    @ObservedObject private var volume = VolumeMonitor.shared
    @ObservedObject private var brightness = BrightnessMonitor.shared
    @ObservedObject private var budgetAlerts = BudgetAlertCenter.shared
    @ObservedObject private var battery = BatteryIndicator.shared
    /// The session whose permission request is showing as the approval drop-down.
    @State private var approvalPeekSessionId: String?
    /// The request on the approval card and when it appeared, so the Allow shortcut can't hit one just swapped in.
    @State private var shownApproval: (requestId: String, at: Date)?
    /// True when the panel opened by itself for an approval, so it closes again once answered.
    @State private var openedForApproval = false
    /// Home's measured height (scaled), so the glass ends right below the music strip.
    @State private var measuredHomeOverviewHeight: CGFloat?
    @State private var measuredApprovalHeight: CGFloat?
    @ObservedObject private var fileShelf = FileShelfStore.shared
    @State private var showingUsageDetail = false
    @State private var usageDetailProvider: AgentProvider?
    @State private var usageDetailClaudeAccountId: String?
    @State private var showingSessionActivity = false
    // Sound pickers also write this key, so read it live rather than caching it at launch.
    @AppStorage(AppSettings.isMutedKey) private var isMuted = false
    @State private var isActivityCollapsed = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @State private var hoveredSessionId: String?
    @State private var spriteHandoff: SpriteHandoff?
    @State private var spriteHandoffProgress: CGFloat = 0
    @State private var spriteHandoffGeneration = 0
    // Set once the expanded panel has finished fading out the collapsed header sprites.
    @State private var hasExpandedPanelSettled = false
    @State var launchGlowVisible = false
    @State var launchGlowProgress: Double = 0
    @State var isLaunchWavePreparing = false
    @State var launchWave: LaunchWave?

    private var sessionStore: SessionStore {
        stateMachine.sessionStore
    }

    private var activeSession: SessionData? {
        sessionStore.effectiveSession
    }

    static func panelMode(showGrassIsland: Bool, isActivityCollapsed: Bool) -> ExpandedPanelMode {
        if !showGrassIsland { return .compact }
        return isActivityCollapsed ? .islandOnly : .full
    }

    private var panelMode: ExpandedPanelMode {
        Self.panelMode(showGrassIsland: showGrassIsland, isActivityCollapsed: isActivityCollapsed)
    }

    private var notchSize: CGSize { panelManager.notchSize }
    private var isExpanded: Bool { panelManager.isExpanded }
    private var collapsedMode: NotchPanelManager.CollapsedMode { panelManager.collapsedMode }
    private var isCompactIdle: Bool { !isExpanded && collapsedMode == .compactIdle }
    private var leftContent: NotchSlotContent {
        NotchSlotContent(rawValue: leftContentRaw) ?? .ring
    }

    private var rightContent: NotchSlotContent {
        NotchSlotContent(rawValue: rightContentRaw) ?? .latest
    }

    private func spriteContent(for content: NotchSlotContent, side: NotchSide) -> HeaderSpriteContent? {
        let excluded = (side == .left ? rightContent : leftContent).spriteProvider
        if let session = sessionForSprite(content, excluding: excluded) {
            return HeaderSpriteContent(state: session.state, mirrorSeed: session.id, idleSince: session.lastActivity)
        }
        if let launchWave,
           contentAcceptsSprite(content, spriteFamily: launchWave.state.spriteFamily, excluding: excluded) {
            return HeaderSpriteContent(
                state: launchWave.state,
                mirrorSeed: "launch-wave-\(launchWave.state.spriteFamily.rawValue)",
                startedAt: launchWave.startedAt,
                repeatsAnimation: false,
                scale: LaunchWaveTiming.spriteScale,
                xOffset: LaunchWaveTiming.horizontalOffset
            )
        }
        return nil
    }

    private func sessionForSprite(_ content: NotchSlotContent, excluding excluded: AgentProvider?) -> SessionData? {
        switch content {
        case .claude: sessionStore.latestSession(for: .claude)
        case .codex: sessionStore.latestSession(for: .codex)
        case .latest: sessionStore.latestSession(excluding: excluded)
        case .nothing, .ring: nil
        }
    }

    private func contentAcceptsSprite(
        _ content: NotchSlotContent,
        spriteFamily: MochiSpriteFamily,
        excluding excluded: AgentProvider?
    ) -> Bool {
        switch content {
        case .claude: spriteFamily == AgentProvider.claude.spriteFamily
        case .codex: spriteFamily == AgentProvider.codex.spriteFamily
        case .latest: spriteFamily != excluded?.spriteFamily
        case .nothing, .ring: false
        }
    }

    static func shouldRenderGrassIsland(
        isExpanded: Bool,
        showingPanelSettings: Bool,
        mode: ExpandedPanelMode,
        keepsGrassIslandRenderedForHandoff: Bool = false
    ) -> Bool {
        shouldShowGrassIsland(isExpanded: isExpanded, showingPanelSettings: showingPanelSettings, mode: mode)
            || keepsGrassIslandRenderedForHandoff
    }

    static func shouldShowGrassIsland(
        isExpanded: Bool,
        showingPanelSettings: Bool,
        mode: ExpandedPanelMode
    ) -> Bool {
        isExpanded && !showingPanelSettings && mode != .compact
    }

    private var shouldRenderGrassIsland: Bool {
        Self.shouldRenderGrassIsland(
            isExpanded: isExpanded,
            showingPanelSettings: panelTab != .home || isShowingApprovalPeek || isShowingLyrics,
            mode: panelMode,
            keepsGrassIslandRenderedForHandoff: spriteHandoff?.keepsGrassIslandRendered == true
        )
    }

    private var shouldShowGrassIsland: Bool {
        Self.shouldShowGrassIsland(
            isExpanded: isExpanded,
            showingPanelSettings: panelTab != .home || isShowingApprovalPeek || isShowingLyrics,
            mode: panelMode
        )
    }

    private var collapsedHoverHorizontalInset: CGFloat {
        !isExpanded && panelManager.isCollapsedHovered
            ? NotchPanelManager.collapsedHoverHorizontalInset
            : 0
    }

    private var collapsedHoverBottomInset: CGFloat {
        !isExpanded && panelManager.isCollapsedHovered
            ? NotchPanelManager.collapsedHoverBottomInset
            : 0
    }

    // A little quicker than the original 0.5 s / 0.36 s springs.
    private var panelAnimation: Animation {
        isExpanded
            ? MochiMotion.panel
            : MochiMotion.panelExit
    }

    private var collapsedHoverAnimation: Animation {
        panelManager.isCollapsedHovered
            ? MochiMotion.standard
            : MochiMotion.panelExit
    }

    private var expandedChromeTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: -10)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.18).delay(0.06)),
            removal: .offset(y: -5)
                .combined(with: .opacity)
                .animation(.easeIn(duration: 0.1))
        )
    }

    private var expandedHeaderTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: -7)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.17).delay(0.09)),
            removal: .offset(y: -4)
                .combined(with: .opacity)
                .animation(.easeIn(duration: 0.08))
        )
    }

    private var collapsedHeaderSpriteVisibilityAnimation: Animation {
        isExpanded
            ? .easeOut(duration: SpriteHandoffTiming.headerSpriteFadeOutDuration).delay(SpriteHandoffTiming.headerSpriteFadeOutDelay)
            : .easeOut(duration: SpriteHandoffTiming.headerSpriteFadeInDuration)
    }

    private var collapsedHeaderSpriteScale: CGFloat {
        let hoverScale: CGFloat = !isExpanded && panelManager.isCollapsedHovered ? 1.08 : 1
        return hoverScale * Self.headerSpriteFitScale(
            notchHeight: notchSize.height,
            screenHasNotch: panelManager.screenHasNotch
        )
    }

    static func headerSpriteFitScale(notchHeight: CGFloat, screenHasNotch: Bool) -> CGFloat {
        guard !screenHasNotch else { return 1 }
        let referenceNotchHeight: CGFloat = 38
        let minimumScale: CGFloat = 0.8
        return min(1, max(minimumScale, notchHeight / referenceNotchHeight))
    }

    private var collapsedHeaderSpriteOffsetX: CGFloat {
        let baseOffset: CGFloat = 15
        guard !isExpanded && panelManager.isCollapsedHovered else { return baseOffset }
        return baseOffset + 6
    }

    private var collapsedHeaderSpriteOffsetY: CGFloat {
        let baseOffset: CGFloat = -2
        guard !isExpanded && panelManager.isCollapsedHovered else { return baseOffset }
        return baseOffset + 3
    }

    private func ringOffsetX(side: NotchSide) -> CGFloat {
        var magnitude = sideWidth / 4 + cornerRadiusInsets.closed.top
        if !isExpanded && panelManager.isCollapsedHovered {
            magnitude += 6
        }
        return side == .left ? -magnitude : magnitude
    }

    private func spriteOffsetX(side: NotchSide) -> CGFloat {
        side == .left ? -collapsedHeaderSpriteOffsetX : collapsedHeaderSpriteOffsetX
    }

    private var collapsedUsageRingOffsetY: CGFloat {
        !isExpanded && panelManager.isCollapsedHovered ? 2 : -1
    }

    private var isLaunchWaveActive: Bool {
        launchWave != nil || isLaunchWavePreparing
    }

    // The faded-out header sprite stays in the tree so collapsing fades it back in unchanged,
    // but its timelines would keep ticking at full rate, so pause them.
    private var isCollapsedHeaderSpriteAnimationPaused: Bool {
        animationVisibility.isPaused || (isExpanded && hasExpandedPanelSettled)
    }

    private var collapsedHeaderSpriteVisuals: (opacity: Double, blur: CGFloat) {
        guard let activeSession, let spriteHandoff, spriteHandoff.sessionId == activeSession.id else {
            return (opacity: isExpanded ? 0 : 1, blur: 0)
        }

        let isSource = spriteHandoff.direction == .expanding
        return (
            opacity: SpriteHandoffVisuals.opacity(for: spriteHandoffProgress, isSource: isSource),
            blur: SpriteHandoffVisuals.blur(for: spriteHandoffProgress, isSource: isSource)
        )
    }

    private var sideWidth: CGFloat {
        max(0, notchSize.height - 12) + 24
    }

    private var collapsedSpriteSession: SessionData? {
        sessionForSprite(leftContent, excluding: rightContent.spriteProvider)
            ?? sessionForSprite(rightContent, excluding: leftContent.spriteProvider)
    }

    private var ringProvider: AgentProvider {
        Self.collapsedRingProvider(
            spriteSession: collapsedSpriteSession,
            effectiveSession: activeSession,
            lastUsedProvider: AppSettings.lastUsedAgentProvider
        )
    }

    private var ringClaudeUsageService: ClaudeUsageService {
        ClaudeUsageServices.shared.service(forSession: collapsedSpriteSession ?? activeSession) ?? usageService
    }

    private var ringCodexUsageService: CodexUsageService {
        let session = collapsedSpriteSession ?? activeSession
        let accounts = CodexAccountStore.shared
        guard let account = accounts.account(forSession: session), !account.isDefault else { return codexUsageService }
        return accounts.service(for: account)
    }

    private var ringIsStale: Bool {
        switch ringProvider {
        case .claude: ringClaudeUsageService.isUsageStale
        case .codex: ringCodexUsageService.isUsageStale
        case .gemini: AntigravityUsageService.shared.isStale
        }
    }

    private var collapsedRingContent: CollapsedRingContent? {
        Self.collapsedRingContent(
            isUsageEnabled: AppSettings.isUsageEnabled,
            provider: ringProvider,
            claudeUsage: ringClaudeUsageService.currentUsage,
            codexSessionUsage: ringCodexUsageService.currentUsage,
            codexWeeklyUsage: ringCodexUsageService.currentWeeklyUsage,
            codexHasUnlimitedCredits: ringCodexUsageService.hasUnlimitedCredits,
            geminiUsage: AntigravityUsageService.shared.sessionUsage ?? AntigravityUsageService.shared.primaryUsage
        )
    }

    private var isCollapsedRingVisible: Bool {
        (leftContent == .ring || rightContent == .ring) && collapsedRingContent != nil
    }

    private var compactContentWidth: CGFloat {
        max(0, panelManager.compactNotchRect.width - (cornerRadiusInsets.closed.bottom * 2))
    }

    private var topCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.bottom : cornerRadiusInsets.closed.bottom
    }

    /// Uses the system notch curve in collapsed mode when available.
    private var notchClipShape: AnyShape {
        if !isExpanded, let systemPath = panelManager.systemNotchPath {
            return AnyShape(SystemNotchShape(cgPath: systemPath))
        }
        return AnyShape(NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        ))
    }

    /// The system notch curve can't animate, so the clip shape switches to it as soon as the panel starts closing.
    private var glassOutline: GlassOutline {
        guard panelManager.systemNotchPath != nil else {
            return GlassOutline(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius)
        }
        return GlassOutline(
            topCornerRadius: cornerRadiusInsets.opened.top,
            bottomCornerRadius: cornerRadiusInsets.opened.bottom,
            overscans: !isExpanded
        )
    }

    private var grassHeight: CGFloat {
        let contentHeight = NotchConstants.expandedContentHeight(notchHeight: notchSize.height)
        return (contentHeight * 0.3 + notchSize.height) * panelManager.panelScale
    }

    private var shouldShowBackButton: Bool {
        (showingUsageDetail && panelMode != .islandOnly) ||
        (panelTab == .home && showingSessionActivity && activeSession != nil)
    }

    static let islandOnlyPanelHeight: CGFloat = 190
    static let expandedHeaderTopPadding: CGFloat = 4

    static var expandedHeaderRowHeight: CGFloat {
        PanelHeaderButton.baseSize + expandedHeaderTopPadding
    }

    static func expandedPanelHeight(mode: ExpandedPanelMode, notchHeight: CGFloat) -> CGFloat {
        mode == .islandOnly
            ? islandOnlyPanelHeight
            : NotchConstants.expandedContentHeight(notchHeight: notchHeight)
    }

    private var panelScale: CGFloat { panelManager.panelScale }

    /// Room for the forest at the top of Home (it is drawn behind the panel content).
    private var forestClearance: CGFloat {
        guard showGrassIsland, !isShowingApprovalPeek, !isShowingLyrics else { return 0 }
        return NotchConstants.expandedContentHeight(notchHeight: notchSize.height) * 0.3
    }

    private var fullPanelHeight: CGFloat {
        Self.expandedPanelHeight(mode: panelMode, notchHeight: notchSize.height)
    }

    private var expandedPanelHeight: CGFloat {
        switch panelTab {
        case .files:
            return FileShelfView.height(itemCount: fileShelf.items.count)
        case .calendar:
            return CalendarTabView.panelHeight
        case .tasks:
            return TasksTabView.panelHeight
        case .home:
            if isShowingApprovalPeek {
                return Self.approvalPeekHeight(measured: measuredApprovalHeight, panelScale: panelScale)
            }
            // A clicked session's feed and the usage page use the full height.
            if showingUsageDetail || (showingSessionActivity && activeSession != nil) {
                return fullPanelHeight
            }
            if let measured = measuredHomeOverviewHeight, measured > 0 {
                return measured / panelScale + HomeLayout.bottomPadding
            }
            return HomeLayout.overviewHeight(
                forestClearance: forestClearance,
                sessionCount: sessionStore.listedSessions.count,
                hasMusic: music.track != nil,
                showingFullPlayer: showingFullPlayer,
                showingLyrics: isShowingLyrics
            )
        }
    }

    static let approvalPeekFallbackHeight: CGFloat = 150

    /// Height of the approval drop-down, from the card's own measurement.
    /// Kept apart from Home's measurement: an answered card re-renders without its question while it
    /// animates out, and that short height must not become Home's (the panel stuck halfway up).
    static func approvalPeekHeight(measured: CGFloat?, panelScale: CGFloat) -> CGFloat {
        guard let measured, measured > 0 else { return approvalPeekFallbackHeight }
        return measured / panelScale + HomeLayout.bottomPadding
    }

    /// Everything the expanded panel draws, from the top of the screen down.
    private var expandedVisibleHeight: CGFloat {
        notchSize.height * panelScale + expandedPanelHeight * panelScale + 12
    }

    private var hasPendingAgentQuestion: Bool {
        pendingAnswerSession != nil
    }

    /// The session that has waited longest for an answer, if any.
    private var pendingAnswerSession: SessionData? {
        sessionStore.approvalQueue.first
    }

    private var approvalQueueIds: [String] {
        sessionStore.approvalQueue.map(\.id)
    }

    private var approvalQueuePosition: ApprovalQueuePosition? {
        guard let approvalPeekSessionId else { return nil }
        return ApprovalQueuePosition(currentId: approvalPeekSessionId, queueIds: approvalQueueIds)
    }

    /// Shows the previous (-1) or next (+1) waiting approval in the drop-down.
    private func stepApprovalQueue(by offset: Int) {
        guard let current = approvalPeekSessionId,
              let next = ApprovalQueuePosition.step(from: current, by: offset, in: approvalQueueIds) else { return }
        approvalPeekSessionId = next
    }

    private var pendingAnswerKey: String? {
        guard let session = pendingAnswerSession else { return nil }
        return session.id + ":" + (session.pendingQuestionResponseContext?.requestId
            ?? session.pendingQuestions.first?.question ?? "")
    }

    private var approvalPeekSession: SessionData? {
        guard let approvalPeekSessionId else { return nil }
        return sessionStore.sortedSessions.first { $0.id == approvalPeekSessionId && !$0.pendingQuestions.isEmpty }
    }

    private var isShowingApprovalPeek: Bool {
        isExpanded && panelTab == .home && approvalPeekSession != nil
    }

    private var shownApprovalRequestId: String? {
        isShowingApprovalPeek ? approvalPeekSession?.pendingQuestionResponseContext?.requestId : nil
    }

    /// The question Escape cancels, if one is on screen.
    private var escapeTargetSession: SessionData? {
        guard isExpanded, panelTab == .home,
              let id = ApprovalCardPolicy.escapeTarget(
                  cardSessionId: approvalPeekSession?.id,
                  feedSessionId: activeSession?.id,
                  isFeedShowing: showingSessionActivity && !(showingUsageDetail && panelMode != .islandOnly)
              ) else { return nil }
        return sessionStore.sortedSessions.first { $0.id == id && !$0.pendingQuestions.isEmpty }
    }

    /// Home shows only the lyrics: no forest, sessions or usage, and Escape closes the lyrics first.
    private var isShowingLyrics: Bool {
        isExpanded && panelTab == .home && !isShowingApprovalPeek
            && !showingUsageDetail && !showingSessionActivity
            && LyricsPresentation.isShowing(
                fullPlayer: showingFullPlayer,
                lyricsRequested: showingLyrics,
                hasTrack: music.track != nil,
                state: lyrics.state
            )
    }

    /// L on Home: open the player straight onto the lyrics, or go back to the player.
    private func toggleLyricsFromKeyboard() {
        guard panelTab == .home, !isShowingApprovalPeek,
              !showingUsageDetail, !showingSessionActivity,
              music.track != nil, lyrics.state.hasLyrics else { return }
        let show = !isShowingLyrics
        withAnimation(LyricsPresentation.animation(opening: show, reduceMotion: accessibilityReduceMotion)) {
            if show { showingFullPlayer = true }
            showingLyrics = show
        }
    }

    // MARK: Priority for the closed notch

    private var rankedActivities: [LiveActivity] {
        LiveActivity.ranked(
            needsApproval: showApprovalInNotch && pendingAnswerSession != nil,
            volumeShowing: showVolumeInNotch && (volume.isShowing || brightness.isShowing),
            budgetShowing: budgetAlerts.isShowing,
            batteryShowing: showBatteryInNotch && battery.isShowing,
            timerVisible: showTimerInNotch && focusTimer.isVisible,
            agentWorking: sessionStore.sortedSessions.contains { $0.isProcessing },
            musicPlaying: showMusicInNotch && music.track != nil
        )
    }

    private var primaryActivity: LiveActivity? {
        isExpanded ? nil : (rankedActivities.first == .approval || rankedActivities.first == .volume
            || rankedActivities.first == .budget
            || rankedActivities.first == .battery
            ? rankedActivities.first
            : (showMusicInNotch && music.isShowingTrackChange && isMusicPlaying ? .music : rankedActivities.first))
    }

    private static let islandBadgeLeadingInset: CGFloat = 30
    private static let islandBadgeBottomInset: CGFloat = 6

    private var grassIslandOpacityAnimation: Animation {
        .easeOut(duration: SpriteHandoffTiming.collapseAnimationDuration)
    }

    var body: some View {
        liveActivityHandlers(mainBody)
    }

    /// Reactions to live activities, split out of `mainBody` so the compiler can type-check it.
    private func liveActivityHandlers<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: pendingAnswerKey) { _, sessionId in
            guard sessionId != nil else {
                // Answered (here or in the terminal): fold back up if it opened by itself.
                approvalPeekSessionId = nil
                if openedForApproval {
                    openedForApproval = false
                    panelManager.collapse()
                }
                return
            }
            UISoundService.shared.play(.approvalArrived)
            if isExpanded && approvalPeekSession == nil {
                presentPendingAnswer()
            } else if showApprovalInNotch && !QuietModeDetector.shouldStayQuiet() {
                // Drop down on its own, like a phone's live activity.
                openedForApproval = true
                panelManager.expand()
            }
        }
        // Once the user hovers into a panel that opened by itself, it can take keyboard focus
        // (number shortcuts, Esc). Clicks are already covered by NotchPanel.sendEvent.
        .onReceive(NotificationCenter.default.publisher(for: .mochiAgentShortcut)) { notification in
            guard let action = notification.object as? AgentShortcutAction else { return }
            handleAgentShortcut(action)
        }
        .onChange(of: isShowingApprovalPeek, initial: true) { _, showing in
            GlobalShortcutService.shared.setApprovalCardShowing(showing)
        }
        .onChange(of: shownApprovalRequestId, initial: true) { _, requestId in
            shownApproval = requestId.map { ($0, Date()) }
        }
        .onChange(of: approvalQueueIds) { old, new in
            // A request joined the line behind one already showing: chime, but keep the card.
            if new.count > old.count && !old.isEmpty {
                UISoundService.shared.play(.approvalArrived)
            }
            // The card on screen was answered (here or in the terminal) while others still wait.
            if isExpanded, approvalPeekSessionId != nil, approvalPeekSession == nil, !new.isEmpty {
                presentPendingAnswer()
            }
        }
        .onChange(of: panelManager.hasCursorEnteredExpandedPanel) { _, entered in
            if entered && isExpanded { makePanelKey() }
        }
        .onChange(of: focusTimer.isVisible) { _, _ in panelManager.refreshIdleMode() }
        .onChange(of: collapsedExtraWidth, initial: true) { _, width in
            panelManager.setCollapsedExtraWidth(width)
        }
        .onChange(of: volume.isShowing) { _, _ in panelManager.refreshIdleMode() }
        .onChange(of: brightness.isShowing) { _, _ in panelManager.refreshIdleMode() }
        .onChange(of: budgetAlerts.isShowing) { _, _ in panelManager.refreshIdleMode() }
        .onChange(of: battery.isShowing) { _, _ in panelManager.refreshIdleMode() }
        .animation(accessibilityReduceMotion ? .none : MochiMotion.standard, value: currentWingWidth)
    }

    private func handleCollapseRequest() {
        if let session = escapeTargetSession {
            sessionStore.cancelPendingQuestion(
                in: session.sessionKey,
                requestId: session.pendingQuestionResponseContext?.requestId
            )
            return
        }
        // First Escape leaves lyrics for the player; the next one closes the panel.
        if isShowingLyrics {
            withAnimation(LyricsPresentation.animation(opening: false, reduceMotion: accessibilityReduceMotion)) {
                showingLyrics = false
            }
            return
        }
        if panelTab == .files && FileShelfStore.shared.selection.stepBack() {
            return
        }
        panelManager.collapse()
    }

    private var mainBody: some View {
        VStack(spacing: 0) {
            notchLayout
        }
        .environment(\.liveActivityNamespace, liveActivityNamespace)
        // Right-click the closed notch to start a timer or open the Clock app.
        .contextMenu {
            if !isExpanded {
                TimerMenuItems(timer: focusTimer)
            }
        }
        .padding(
            .horizontal,
            isExpanded
                ? cornerRadiusInsets.opened.top
                : cornerRadiusInsets.closed.bottom + collapsedHoverHorizontalInset
                    + (usesWideWings || isCompactIdle ? 0 : Self.collapsedBreathingRoom)
        )
        .padding(.bottom, isExpanded ? 12 : collapsedHoverBottomInset)
        .background {
            ZStack(alignment: .top) {
                ExpandedGlassBackground(
                    solidHeight: notchSize.height * panelScale,
                    shape: notchClipShape,
                    outline: glassOutline,
                    strength: glassStrength
                )
                    .opacity(isExpanded ? 1 : 0)
                Color.black
                    .opacity(isExpanded ? 0 : 1)
                if shouldRenderGrassIsland {
                    GrassIslandView(
                        sessions: sessionStore.islandSessions,
                        selectedSessionId: sessionStore.selectedSessionId,
                        hoveredSessionId: hoveredSessionId,
                        handoffSessionId: spriteHandoff?.sessionId,
                        handoffProgress: spriteHandoffProgress,
                        isHandoffCollapsing: spriteHandoff?.direction == .collapsing
                    )
                    .environment(\.panelScale, panelScale)
                    .frame(height: grassHeight, alignment: .bottom)
                    .opacity(shouldShowGrassIsland ? 1 : 0)
                    .animation(grassIslandOpacityAnimation, value: shouldShowGrassIsland)
                }
            }
        }
        .overlay(alignment: .top) {
            if shouldShowGrassIsland {
                GrassTapOverlay(
                    sessions: sessionStore.islandSessions,
                    hoveredSessionId: $hoveredSessionId,
                    handoffSessionId: spriteHandoff?.sessionId,
                    handoffProgress: spriteHandoffProgress,
                    isHandoffCollapsing: spriteHandoff?.direction == .collapsing,
                    onSelectSession: { sessionId in
                        selectGrassSession(sessionId)
                    }
                )
                .environment(\.panelScale, panelScale)
                .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .overlay(alignment: .topLeading) {
            if shouldShowGrassIsland, sessionStore.hiddenIslandSessionCount > 0 {
                IslandHiddenSessionsBadge(count: sessionStore.hiddenIslandSessionCount)
                    .environment(\.panelScale, panelScale)
                    // Mirrors the activity chevron's inset, clear of the notch's rounded edge.
                    .padding(.leading, Self.islandBadgeLeadingInset)
                    .padding(.bottom, Self.islandBadgeBottomInset)
                    .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .clipShape(notchClipShape)
        .overlay {
            // Thin light edge around the glass.
            notchClipShape
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.06), .white.opacity(0.03)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.5
                )
                // Liquid Glass draws its own rim on macOS 26.
                .opacity(isExpanded && !Self.usesLiquidGlass ? 1 : 0)
                .allowsHitTesting(false)
        }
        .overlay {
            if !isExpanded && launchGlowVisible {
                LaunchIridescentGlow(
                    progress: launchGlowProgress,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    systemNotchPath: panelManager.systemNotchPath,
                    reduceMotion: accessibilityReduceMotion
                )
                .padding(-LaunchIridescentGlow.bleed)
            }
        }
        .shadow(
            color: .black.opacity(isExpanded ? 0.45 : (panelManager.isCollapsedHovered ? 0.3 : 0)),
            radius: 3,
            y: 1
        )
        .shadow(color: .black.opacity(isExpanded ? 0.35 : 0), radius: 24, y: 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(panelAnimation, value: isExpanded)
        .animation(MochiMotion.quick, value: collapsedMode)
        .animation(collapsedHoverAnimation, value: panelManager.isCollapsedHovered)
        .animation(launchWavePreparationAnimation, value: isLaunchWavePreparing)
        .onAppear(perform: startLaunchGlow)
        .task {
            await startLaunchWave()
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiShouldCollapse)) { _ in
            handleCollapseRequest()
        }
        .onChange(of: isExpanded) { wasExpanded, expanded in
            startSpriteHandoff(
                for: expanded,
                keepsGrassIslandRendered: wasExpanded
            )
            updateKeyboardFocus(for: expanded)
            if expanded {
                isActivityCollapsed = false
                // A session waiting on you opens straight onto its question.
                presentPendingAnswer()
            } else {
                panelTab = .home
                showingFullPlayer = false
                approvalPeekSessionId = nil
                openedForApproval = false
            }
            if !expanded {
                showingSessionActivity = false
                showingUsageDetail = false
                usageDetailProvider = nil
                hoveredSessionId = nil
            }
        }
        // However usage closes (Back, Settings, collapsing), the ring's account only applies to the next ring click.
        .onChange(of: showingUsageDetail) { _, showing in
            if !showing { usageDetailClaudeAccountId = nil }
        }
        .animation(MochiMotion.panel, value: expandedPanelHeight)
        .onChange(of: expandedVisibleHeight, initial: true) { _, height in
            panelManager.setExpandedVisibleHeight(height)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiFileDragEntered)) { _ in
            showingUsageDetail = false
            showingSessionActivity = false
            panelTab = .files
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiPanelKeyCommand)) { notification in
            guard isExpanded, let command = notification.object as? PanelKeyCommand else { return }
            if command == .toggleLyrics {
                toggleLyricsFromKeyboard()
                return
            }
            guard case .selectTab(let tab) = command else { return }
            showingUsageDetail = false
            showingSessionActivity = false
            showingFullPlayer = false
            approvalPeekSessionId = nil
            withAnimation(accessibilityReduceMotion ? nil : PanelTabSwitcher.switchAnimation) { panelTab = tab }
        }
        .onChange(of: sessionStore.activeSessionCount) { _, count in
            if count == 0 {
                showingSessionActivity = false
            }
        }
        .onChange(of: isCollapsedRingVisible) { _, _ in
            panelManager.refreshIdleMode()
        }
        .onChange(of: isMusicPlaying) { _, _ in
            panelManager.refreshIdleMode()
        }
        .onChange(of: music.track?.id) { _, _ in
            panelManager.refreshIdleMode()
        }
        // Lyrics mode belongs to the full player: closing the player (or the panel) forgets it.
        .onChange(of: showingFullPlayer) { _, showing in
            if !showing { showingLyrics = false }
        }
        .animation(MochiMotion.standard, value: isMusicPlaying)
        .environment(\.isAnimationPaused, animationVisibility.isPaused)
    }

    @ViewBuilder
    private var notchLayout: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .center, spacing: 0) {
                headerRow
                    .frame(height: isExpanded ? notchSize.height : collapsedRowHeight)

                if isExpanded {
                    Spacer()
                        .frame(height: notchSize.height * (panelScale - 1))

                    ExpandedPanelView(
                        sessionStore: sessionStore,
                        usageService: usageService,
                        codexUsageService: CodexUsageService.shared,
                        usageDetailProvider: $usageDetailProvider,
                        usageDetailClaudeAccountId: usageDetailClaudeAccountId,
                        showingSessionActivity: $showingSessionActivity,
                        showingUsageDetail: $showingUsageDetail,
                        isActivityCollapsed: $isActivityCollapsed,
                        hoveredSessionId: $hoveredSessionId,
                        panelTab: panelTab,
                        forestClearance: forestClearance * panelScale,
                        showingFullPlayer: $showingFullPlayer,
                        showingLyrics: $showingLyrics,
                        onHomeOverviewHeight: { height in
                            if abs((measuredHomeOverviewHeight ?? 0) - height) > 0.5 {
                                measuredHomeOverviewHeight = height
                            }
                        },
                        onApprovalHeight: { height in
                            // Only a card that is still asking sizes the drop-down.
                            guard isShowingApprovalPeek else { return }
                            if abs((measuredApprovalHeight ?? 0) - height) > 0.5 {
                                measuredApprovalHeight = height
                            }
                        },
                        approvalSession: isShowingApprovalPeek ? approvalPeekSession : nil,
                        approvalQueuePosition: isShowingApprovalPeek ? approvalQueuePosition : nil,
                        onApprovalStep: { offset in stepApprovalQueue(by: offset) },
                        onApprovalOpenFeed: {
                            if let session = approvalPeekSession {
                                approvalPeekSessionId = nil
                                openedForApproval = false
                                sessionStore.selectSession(matchingStableId: session.id)
                                showingSessionActivity = true
                            }
                        },
                        onApprovalAnswered: {}
                    )
                    .environment(\.panelScale, panelScale)
                    .frame(
                        width: NotchConstants.expandedPanelContentWidth * panelScale,
                        height: expandedPanelHeight * panelScale
                    )
                    .transition(expandedChromeTransition)
                }
            }

            if isExpanded {
                MochiGlassGroup(spacing: 4 * panelScale) {
                HStack(spacing: 0) {
                    // Each side is capped at the room beside the camera, so nothing slides under it.
                    HStack(spacing: 4 * panelScale) {
                        if shouldShowBackButton {
                            backButton
                                .padding(.leading, 7 * panelScale)
                        } else {
                            PanelTabSwitcher(selection: $panelTab, availableWidth: headerSideWidth - 4 * panelScale)
                        }
                    }
                    .padding(.leading, 4 * panelScale)
                    .frame(maxWidth: headerSideWidth, alignment: .leading)
                    Spacer(minLength: 0)
                    headerButtons
                        .frame(maxWidth: headerSideWidth, alignment: .trailing)
                }
                }
                .padding(.top, Self.expandedHeaderTopPadding * panelScale)
                .padding(.horizontal, 8 * panelScale)
                .environment(\.panelScale, panelScale)
                .frame(
                    width: NotchConstants.expandedPanelContentWidth * panelScale,
                    height: Self.expandedHeaderRowHeight * panelScale,
                    alignment: .top
                )
                .transition(expandedHeaderTransition)
            }
        }
    }

    /// Room on each side of the camera in the expanded header (it has 8 pt of padding on each side).
    private var headerSideWidth: CGFloat {
        Self.headerSideWidth(
            contentWidth: NotchConstants.expandedPanelContentWidth * panelScale,
            notchWidth: notchSize.width
        )
    }

    static func headerSideWidth(contentWidth: CGFloat, notchWidth: CGFloat) -> CGFloat {
        max(0, (contentWidth - notchWidth) / 2 - 8 - 4)
    }

    private var pinButtonLabel: String {
        panelManager.isPinned ? String(localized: "Unpin panel") : String(localized: "Pin panel")
    }

    static var usesLiquidGlass: Bool {
        if #available(macOS 26.0, *) { true } else { false }
    }

    private var headerButtons: some View {
        HStack(spacing: 4 * panelScale) {
            PanelHeaderButton(
                sfSymbol: panelTab == .tasks ? "checklist.checked" : PanelTab.tasks.symbol,
                label: PanelTab.tasks.label,
                action: {
                    withAnimation(accessibilityReduceMotion ? nil : PanelTabSwitcher.switchAnimation) {
                        panelTab = panelTab == .tasks ? .home : .tasks
                    }
                }
            )
            PanelHeaderButton(
                sfSymbol: panelManager.isPinned ? "pin.fill" : "pin",
                label: pinButtonLabel,
                action: { panelManager.togglePin() }
            )
            PanelHeaderButton(
                sfSymbol: "gearshape",
                label: String(localized: "Settings"),
                action: {
                    haptics.playNavigationTap()
                    SettingsWindowController.shared.show()
                    if !panelManager.isPinned { panelManager.collapse() }
                }
            )
        }
        .padding(.trailing, 8)
    }

    private var backButton: some View {
        Button(action: goBack) {
            HStack(spacing: 5 * panelScale) {
                Image(systemName: "chevron.left")
                    .panelFont(.footnote, weight: .semibold)
                Text("Back")
                    .panelFont(.body, weight: .medium)
            }
            .foregroundColor(MochiInk.secondary)
        }
        .buttonStyle(.plain)
    }

    private func goBack() {
        if showingUsageDetail {
            showingUsageDetail = false
            usageDetailProvider = nil
        } else if showingSessionActivity {
            showingSessionActivity = false
            sessionStore.clearSelectedSession()
        }
    }

    /// Permission requests get the compact approval drop-down; other questions open the session's feed.
    private func presentPendingAnswer() {
        guard let session = pendingAnswerSession else { return }
        panelTab = .home
        showingUsageDetail = false
        showingFullPlayer = false
        if session.pendingQuestionResponseContext?.kind == .permissionRequest || session.pendingQuestionResponseContext == nil {
            approvalPeekSessionId = session.id
        } else {
            sessionStore.selectSession(matchingStableId: session.id)
            showingSessionActivity = true
        }
    }

    /// ⌃⌥↩ / ⌃⌥⌫ answer the approval on screen; ⌃⌥← → step through approvals, or sessions when none shows.
    private func handleAgentShortcut(_ action: AgentShortcutAction) {
        if action.needsApprovalCard {
            guard isShowingApprovalPeek,
                  let session = approvalPeekSession,
                  let context = session.pendingQuestionResponseContext,
                  context.kind == .permissionRequest,
                  let question = session.pendingQuestions.first,
                  let index = action.answerIndex(for: question),
                  let shownApproval, shownApproval.requestId == context.requestId,
                  ApprovalCardPolicy.accepts(optionLabel: question.options[index].label, shownAt: shownApproval.at) else { return }
            if action == .allow { haptics.playConfirm() }
            _ = sessionStore.answerPendingQuestions(
                in: session.sessionKey,
                requestId: context.requestId,
                selectedOptionIndexesByQuestion: [0: index]
            )
            return
        }
        let offset = action == .next ? 1 : -1
        if isShowingApprovalPeek {
            stepApprovalQueue(by: offset)
            return
        }
        let ids = sessionStore.listedSessions.map(\.id)
        let current = showingSessionActivity ? sessionStore.selectedSessionId : nil
        guard let nextId = AgentShortcutAction.cycledSessionId(from: current, by: offset, in: ids) else { return }
        panelTab = .home
        showingUsageDetail = false
        usageDetailProvider = nil
        showingFullPlayer = false
        haptics.playSessionSelection()
        sessionStore.selectSession(matchingStableId: nextId)
        showingSessionActivity = true
        if !isExpanded { panelManager.expand() }
    }

    private func selectGrassSession(_ sessionId: String) {
        showingUsageDetail = false
        usageDetailProvider = nil
        showingFullPlayer = false

        let shouldPlayHaptic = sessionStore.selectedSessionId != sessionId || !showingSessionActivity
        if shouldPlayHaptic {
            haptics.playSessionSelection()
        }

        if let session = sessionStore.selectSession(matchingStableId: sessionId) {
            TerminalJumpService.shared.jump(to: session)
        }
        showingSessionActivity = true
    }

    @ViewBuilder
    private var headerRow: some View {
        if isCompactIdle && launchWave == nil && !isLaunchWavePreparing && primaryActivity == nil {
            Color.clear
                .frame(width: compactContentWidth)
        } else if usesWideWings {
            // Volume, timer and approvals: wings sized to their content, sitting fully outside the camera.
            let wing = currentWingWidth
            HStack(spacing: 0) {
                wideLeftWing
                    .id(primaryActivity)
                    .transition(.liveActivitySwap(reduceMotion: accessibilityReduceMotion))
                    .padding(.trailing, Self.liveWingInnerPadding)
                    .frame(width: wing + Self.liveWingInnerPadding, height: collapsedRowHeight, alignment: .trailing)
                Color.clear
                    .frame(width: notchSize.width)
                wideRightWing
                    .id(primaryActivity)
                    .transition(.liveActivitySwap(reduceMotion: accessibilityReduceMotion))
                    .padding(.leading, Self.liveWingInnerPadding)
                    .frame(width: wing + Self.liveWingInnerPadding, height: collapsedRowHeight, alignment: .leading)
            }
            .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2), value: primaryActivity)
            .transition(.liveActivitySwap(reduceMotion: accessibilityReduceMotion))
        } else {
            HStack(spacing: 0) {
                if Self.shouldShowMusicSlot(
                    activity: primaryActivity,
                    musicAvailable: showMusicInNotch && music.track != nil
                ) {
                    musicSlot
                } else {
                    slotView(leftContent, side: .left)
                }

                Color.clear
                    .frame(width: notchSize.width - cornerRadiusInsets.closed.top - sideWidth)

                slotView(rightContent, side: .right)
            }
        }
    }

    /// Gap between the camera's edge and wing content.
    static let liveWingInnerPadding: CGFloat = 8
    /// Extra room on each side of the usual mascot and usage-ring notch.
    static let collapsedBreathingRoom: CGFloat = 3

    /// Content width of each wing: just enough for the widest side of that activity.
    static func liveWingWidth(for activity: LiveActivity?) -> CGFloat {
        switch activity {
        case .timer: 40          // ring on the left, "24:13" on the right
        case .volume: 132        // label on the left, level bar and percentage on the right
        case .budget: 120        // gauge and "Claude 82%" on the left, "resets in 1h 20m" on the right
        case .battery: 112       // bolt and "Charging" on the left, battery and percentage on the right
        case .approval: 44       // mascot on the left, "Allow?" on the right
        case .agent, .music, nil: 0
        }
    }

    private var isTrackPeek: Bool {
        primaryActivity == .music && music.isShowingTrackChange
    }

    private var currentWingWidth: CGFloat {
        isTrackPeek ? 180 : Self.liveWingWidth(for: primaryActivity)
    }

    private var usesWideWings: Bool { currentWingWidth > 0 }

    private var showingBrightness: Bool {
        brightness.isShowing && (!volume.isShowing || brightness.lastChangedAt > volume.lastChangedAt)
    }

    private var indicatorLevel: Float { showingBrightness ? brightness.level : volume.level }
    private var indicatorMuted: Bool { !showingBrightness && volume.isMuted }

    /// All closed activities stay within the menu bar row.
    private var collapsedRowHeight: CGFloat {
        notchSize.height
    }

    /// How much wider each side of the closed notch gets for a wing of `wingWidth`.
    static func liveWingExtraWidth(wingWidth: CGFloat, notchWidth: CGFloat, sideWidth: CGFloat, cornerInset: CGFloat) -> CGFloat {
        let wide = (wingWidth + liveWingInnerPadding) * 2 + notchWidth
        let usual = notchWidth - cornerInset + sideWidth
        return max(0, (wide - usual) / 2)
    }

    private var collapsedExtraWidth: CGFloat {
        guard !isExpanded else { return 0 }
        guard usesWideWings else { return isCompactIdle ? 0 : Self.collapsedBreathingRoom }
        return Self.liveWingExtraWidth(
            wingWidth: currentWingWidth,
            notchWidth: notchSize.width,
            sideWidth: sideWidth,
            cornerInset: cornerRadiusInsets.closed.top
        )
    }

    /// Left wing of a wide activity: the speaker and level, the timer ring, or the waiting agent's mascot.
    @ViewBuilder
    private var wideLeftWing: some View {
        switch primaryActivity {
        case .approval:
            if let session = pendingAnswerSession {
                SessionSpriteView(
                    state: session.state,
                    isPrimarySprite: true,
                    mirrorSeed: session.id,
                    animationStartDate: SpriteAnimationPhase.sharedLoopAnchor,
                    repeatsAnimation: true,
                    idleSince: session.lastActivity
                )
                .scaleEffect(collapsedHeaderSpriteScale, anchor: .bottom)
                .frame(width: Self.liveWingWidth(for: .approval), height: notchSize.height)
                .offset(y: collapsedHeaderSpriteOffsetY)
                .overlay(alignment: .topLeading) {
                    if approvalQueueIds.count > 1 {
                        ApprovalCountBadge(count: approvalQueueIds.count, provider: session.provider)
                    }
                }
            }
        case .volume:
            HStack(spacing: 8) {
                Image(systemName: showingBrightness ? "sun.max.fill" : (indicatorMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                Text(showingBrightness ? "Brightness" : "Volume")
            }
            .font(.system(size: PanelTextStyle.headline.rawValue, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .budget:
            BudgetWingLabel(alert: budgetAlerts.alert)
        case .battery:
            BatteryWingLabel(event: battery.event, reduceMotion: accessibilityReduceMotion)
        case .timer:
            TimerWingRing(timer: focusTimer)
        case .music:
            HStack(spacing: 8) {
                Group {
                    if let artwork = music.artwork {
                        Image(nsImage: artwork).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note").foregroundStyle(.white)
                    }
                }
                .frame(width: min(22, notchSize.height - 6), height: min(22, notchSize.height - 6))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .liveActivityMorph(.albumArt)
                Text(music.track?.title ?? "")
                    .font(.system(size: PanelTextStyle.headline.rawValue, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(music.palette.start)
        case .agent, nil:
            EmptyView()
        }
    }

    /// Right wing of a wide activity: "Allow?", the volume bar, or the time left.
    @ViewBuilder
    private var wideRightWing: some View {
        switch primaryActivity {
        case .approval:
            ApprovalWingView(
                provider: pendingAnswerSession?.provider ?? .claude,
                isPermission: pendingAnswerSession?.pendingQuestionResponseContext?.kind != .askUserQuestion
            )
        case .volume:
            HStack(spacing: 8) {
                VolumeWingBar(level: indicatorLevel, isMuted: indicatorMuted)
                    .frame(width: 64)
                Text("\(Int(((indicatorMuted ? 0 : indicatorLevel) * 100).rounded()))%")
                    .font(.system(size: PanelTextStyle.body.rawValue, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(MochiInk.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showingBrightness ? "Brightness" : "Volume")
            .accessibilityValue("\(Int(((indicatorMuted ? 0 : indicatorLevel) * 100).rounded())) percent")
        case .budget:
            BudgetWingDetail(alert: budgetAlerts.alert)
        case .battery:
            BatteryWingLevel(event: battery.event, percent: battery.percent)
        case .timer:
            TimerWingText(timer: focusTimer)
        case .music:
            HStack(spacing: 10) {
                Text(music.track?.artist ?? "")
                    .font(.system(size: PanelTextStyle.headline.rawValue, weight: .medium))
                    .lineLimit(1)
                WaveformView(isPlaying: isMusicPlaying, barCount: 5, palette: music.palette)
                    .frame(width: 20, height: 16)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .foregroundStyle(music.palette.start)
        case .agent, nil:
            EmptyView()
        }
    }

    private var isMusicPlaying: Bool {
        music.isPlaying && music.track != nil
    }

    static func shouldShowMusicSlot(activity: LiveActivity?, musicAvailable: Bool) -> Bool {
        musicAvailable && (activity == .music || activity == .agent)
    }

    /// Keep the left waveform visible while paused so it can settle to a flat baseline.
    private var musicSlot: some View {
        WaveformView(isPlaying: isMusicPlaying, barCount: 5, palette: music.palette)
            .frame(width: sideWidth * 0.5, height: notchSize.height * 0.42)
            .frame(width: sideWidth, height: notchSize.height)
            // Nudged out of the camera, but not so far that the notch's outer curve clips it.
            .offset(x: -sideWidth / 4)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isExpanded else { return }
                        panelTab = .home
                        panelManager.expand()
                    }
            )
            .transition(.liveActivitySwap(reduceMotion: accessibilityReduceMotion))
    }

    @ViewBuilder
    private func slotView(_ content: NotchSlotContent, side: NotchSide) -> some View {
        switch content {
        case .nothing:
            emptySlot(side: side)
        case .ring:
            ringSlot(side: side)
        case .latest, .claude, .codex:
            spriteSlot(content: spriteContent(for: content, side: side), side: side)
                .simultaneousGesture(collapsedSpriteGesture(for: content, side: side))
        }
    }

    /// Album art fills only an otherwise-empty right slot in the closed notch.
    @ViewBuilder
    private func emptySlot(side: NotchSide) -> some View {
        if side == .right, !isExpanded, showMusicInNotch, music.track != nil,
           let artwork = music.artwork {
            Button {
                panelTab = .home
                panelManager.expand()
            } label: {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: min(22, notchSize.height - 8), height: min(22, notchSize.height - 8))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .liveActivityMorph(.albumArt)
                    .frame(width: sideWidth, height: notchSize.height)
                    .offset(x: ringOffsetX(side: .right))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show now playing")
        } else {
            Color.clear.frame(width: sideWidth)
        }
    }

    private func collapsedSpriteGesture(for content: NotchSlotContent, side: NotchSide) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isExpanded else { return }
                let excluded = (side == .left ? rightContent : leftContent).spriteProvider
                guard let session = sessionForSprite(content, excluding: excluded) else { return }
                sessionStore.selectSession(matchingStableId: session.id)
                showingSessionActivity = true
                panelTab = .home
                panelManager.expand()
            }
    }

    @ViewBuilder
    private func ringSlot(side: NotchSide) -> some View {
        if let collapsedRingContent, !isLaunchWaveActive {
            UsageRingView(content: collapsedRingContent, isStale: ringIsStale)
                .opacity(collapsedHeaderSpriteVisuals.opacity)
                .animation(collapsedHeaderSpriteVisibilityAnimation, value: isExpanded)
                .frame(width: sideWidth)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isExpanded else { return }
                            isActivityCollapsed = false
                            usageDetailProvider = ringProvider
                            usageDetailClaudeAccountId = ClaudeUsageServices.shared.account(forSession: collapsedSpriteSession ?? activeSession)?.id
                            showingUsageDetail = true
                            panelTab = .home
                            panelManager.expand()
                        }
                )
                .scaleEffect(collapsedHeaderSpriteScale, anchor: .bottom)
                .offset(x: ringOffsetX(side: side), y: collapsedUsageRingOffsetY)
        } else {
            emptySlot(side: side)
        }
    }

    @ViewBuilder
    private func spriteSlot(content: HeaderSpriteContent?, side: NotchSide) -> some View {
        if let content {
            SessionSpriteView(
                state: content.state,
                isPrimarySprite: true,
                mirrorSeed: content.mirrorSeed,
                animationStartDate: content.startedAt,
                repeatsAnimation: content.repeatsAnimation,
                idleSince: content.idleSince
            )
            .scaleEffect(collapsedHeaderSpriteScale * content.scale, anchor: .bottom)
            .offset(x: content.xOffset)
            .offset(x: spriteOffsetX(side: side), y: collapsedHeaderSpriteOffsetY)
            .frame(width: sideWidth)
            .opacity(collapsedHeaderSpriteVisuals.opacity)
            .blur(radius: collapsedHeaderSpriteVisuals.blur)
            .animation(collapsedHeaderSpriteVisibilityAnimation, value: isExpanded)
            .environment(\.isAnimationPaused, isCollapsedHeaderSpriteAnimationPaused)
        } else {
            emptySlot(side: side)
        }
    }

    private func startSpriteHandoff(for expanded: Bool, keepsGrassIslandRendered: Bool) {
        spriteHandoffGeneration += 1
        let generation = spriteHandoffGeneration
        hasExpandedPanelSettled = false

        if let activeSession, panelMode != .compact {
            spriteHandoff = SpriteHandoff(
                direction: expanded ? .expanding : .collapsing,
                sessionId: activeSession.id,
                keepsGrassIslandRendered: keepsGrassIslandRendered
            )
            spriteHandoffProgress = 0

            withAnimation(.easeOut(duration: SpriteHandoffTiming.animationDuration(for: expanded))) {
                spriteHandoffProgress = 1
            }
        } else {
            spriteHandoff = nil
            spriteHandoffProgress = 0
        }

        Task { @MainActor in
            // Also outlasts the header sprite's plain fade-out when there's no handoff.
            try? await Task.sleep(for: SpriteHandoffTiming.cleanupDelay(for: expanded))
            guard generation == spriteHandoffGeneration else { return }
            spriteHandoff = nil
            spriteHandoffProgress = 0
            hasExpandedPanelSettled = expanded
        }
    }

    /// An approval drop-down opens on its own and must not take keystrokes from the terminal.
    static func shouldTakeKeyFocusOnExpand(expanded: Bool, openedForApproval: Bool) -> Bool {
        expanded && !openedForApproval
    }

    private func updateKeyboardFocus(for expanded: Bool) {
        guard Self.shouldTakeKeyFocusOnExpand(expanded: expanded, openedForApproval: openedForApproval) else { return }
        makePanelKey()
    }

    private func makePanelKey() {
        NSApp.windows.first(where: { $0 is NotchPanel })?.makeKey()
    }

    private func toggleMute() {
        haptics.playToggle()
        AppSettings.toggleMute()
    }
}

#if !MOCHI_CLI_BUILD
#Preview {
    NotchContentView()
        .frame(width: 400, height: 200)
}

#endif
