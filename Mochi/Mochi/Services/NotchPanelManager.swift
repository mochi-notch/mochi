import AppKit

@MainActor
@Observable
final class NotchPanelManager {
    enum CollapsedMode: Equatable {
        case normalCollapsed
        case compactIdle
    }

    static let shared = NotchPanelManager()
    // Reference hover growth reads wider than taller, so keep the hover expansion biased horizontally.
    static let collapsedHoverHorizontalInset: CGFloat = 7.5
    static let collapsedHoverBottomInset: CGFloat = 0

    private static let compactNotchPaddingTotal: CGFloat = 16
    private static func makeCompactNotchRect(notchSize: CGSize, notchRect: CGRect) -> CGRect {
        CGRect(
            x: notchRect.midX - ((notchSize.width + compactNotchPaddingTotal) / 2),
            y: notchRect.minY,
            width: notchSize.width + compactNotchPaddingTotal,
            height: notchRect.height
        )
    }
    private static func makeCollapsedHoverRect(baseRect: CGRect) -> CGRect {
        CGRect(
            x: baseRect.minX - collapsedHoverHorizontalInset,
            y: baseRect.minY - collapsedHoverBottomInset,
            width: baseRect.width + (collapsedHoverHorizontalInset * 2),
            height: baseRect.height + collapsedHoverBottomInset
        )
    }

    private let notificationCenter: NotificationCenter
    private let userDefaults: UserDefaults
    private let hoverExitDelay: Duration
    /// Fixed delays (tests); nil means "read the user's Settings each time".
    private let hoverExpandDelayOverride: Duration?
    private let hoverCollapseDelayOverride: Duration?
    private var hoverExpandDelay: Duration {
        hoverExpandDelayOverride ?? MochiPreferences.hoverOpenDelay(in: userDefaults)
    }
    private var hoverCollapseDelay: Duration {
        hoverCollapseDelayOverride ?? MochiPreferences.hoverCloseDelay(in: userDefaults)
    }
    private let isTextEditingActive: @MainActor () -> Bool
    private let activeSessionCountProvider: @MainActor () -> Int
    private let collapsedRingVisibleProvider: @MainActor () -> Bool
    private let mouseLocationProvider: @MainActor () -> CGPoint
    private let pinToggleFeedback: @MainActor () -> Void

    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    private var cachedShouldUseCompactIdle = false
    private var observedShowSpriteWhenIdle = false
    @ObservationIgnored private var pendingHoverExitTask: Task<Void, Never>?
    @ObservationIgnored private var pendingHoverExpandTask: Task<Void, Never>?
    @ObservationIgnored private var pendingHoverCollapseTask: Task<Void, Never>?
    private(set) var hasCursorEnteredExpandedPanel = false
    private var mouseDownMonitor: EventMonitor?
    /// Outside clicks only matter while the panel is open, so this is installed only then.
    private var globalMouseDownMonitor: EventMonitor?
    private var scrollMonitor: EventMonitor?
    private var scrollSwipeRecognizer = SwipeRecognizer(axis: .vertical)

    private(set) var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            if isExpanded {
                globalMouseDownMonitor?.start()
            } else {
                globalMouseDownMonitor?.stop()
            }
        }
    }
    private(set) var isPinned = false
    private(set) var isCollapsedHovered = false
    private(set) var collapsedMode: CollapsedMode = .normalCollapsed
    private(set) var notchSize: CGSize = .zero
    private(set) var screenHasNotch = false
    private(set) var notchRect: CGRect = .zero
    private(set) var compactNotchRect: CGRect = .zero
    private(set) var panelRect: CGRect = .zero
    /// Height of what the expanded panel actually draws (notch row included), when known.
    /// Hover-out and click-outside use it, so a short tab closes as soon as the pointer leaves it.
    private(set) var expandedVisibleHeight: CGFloat?

    /// The part of `panelRect` the expanded panel really covers, plus a little slack below it.
    var interactivePanelRect: CGRect {
        guard let expandedVisibleHeight, expandedVisibleHeight > 0, !panelRect.isEmpty else { return panelRect }
        let height = min(panelRect.height, expandedVisibleHeight + Self.expandedHoverSlack)
        return CGRect(x: panelRect.minX, y: panelRect.maxY - height, width: panelRect.width, height: height)
    }

    static let expandedHoverSlack: CGFloat = 14

    func setExpandedVisibleHeight(_ height: CGFloat?) {
        guard expandedVisibleHeight != height else { return }
        expandedVisibleHeight = height
        notificationCenter.post(name: .mochiPanelExpansionDidChange, object: self)
    }
    private(set) var panelScale: CGFloat = 1
    private(set) var visibleScreenHeight: CGFloat = 0
    /// The exact notch shape from the system bezel path, or nil if unavailable
    private(set) var systemNotchPath: CGPath?

    /// How far the closed notch currently reaches past its usual width on each side,
    /// while a live activity (volume, timer, approval) needs room outside the camera.
    private(set) var collapsedExtraWidth: CGFloat = 0

    func setCollapsedExtraWidth(_ width: CGFloat) {
        let width = max(0, width)
        guard abs(collapsedExtraWidth - width) > 0.5 else { return }
        collapsedExtraWidth = width
        // The hover and click areas follow the notch's new width.
        notificationCenter.post(name: .mochiPanelExpansionDidChange, object: self)
    }

    static func widen(_ rect: CGRect, by extraWidth: CGFloat) -> CGRect {
        guard extraWidth > 0, !rect.isEmpty else { return rect }
        return rect.insetBy(dx: -extraWidth, dy: 0)
    }

    private var collapsedBaseRect: CGRect {
        collapsedMode == .compactIdle ? compactNotchRect : Self.widen(notchRect, by: collapsedExtraWidth)
    }

    var activeCollapsedRect: CGRect {
        isCollapsedHovered ? Self.makeCollapsedHoverRect(baseRect: collapsedBaseRect) : collapsedBaseRect
    }

    var collapsedTrackingRect: CGRect {
        Self.makeCollapsedHoverRect(baseRect: Self.widen(notchRect, by: collapsedExtraWidth))
    }

    init(
        notificationCenter: NotificationCenter = .default,
        userDefaults: UserDefaults = .standard,
        hoverExitDelay: Duration = .zero,
        hoverExpandDelay: Duration? = nil,
        hoverCollapseDelay: Duration? = nil,
        activeSessionCountProvider: @escaping @MainActor () -> Int = { SessionStore.shared.activeSessionCount },
        collapsedRingVisibleProvider: @escaping @MainActor () -> Bool = {
            guard AppSettings.isUsageEnabled,
                  AppSettings.notchLeftContent == .ring || AppSettings.notchRightContent == .ring else {
                return false
            }
            let provider = AppSettings.lastUsedAgentProvider
            return NotchContentView.collapsedRingPercentage(
                isUsageEnabled: AppSettings.isUsageEnabled,
                provider: provider,
                claudeUsage: ClaudeUsageServices.shared.current.currentUsage,
                codexSessionUsage: CodexUsageService.shared.currentUsage,
                codexWeeklyUsage: CodexUsageService.shared.currentWeeklyUsage,
                pool: T3UsageStore.shared.shownPool(for: provider)
            ) != nil
        },
        mouseLocationProvider: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        isTextEditingActive: @escaping @MainActor () -> Bool = {
            (NSApp.keyWindow as? NotchPanel)?.firstResponder is NSTextView
        },
        pinToggleFeedback: @escaping @MainActor () -> Void = { HapticService.shared.playToggle() },
        startEventMonitors: Bool = true,
        observeExternalState: Bool = true
    ) {
        self.notificationCenter = notificationCenter
        self.userDefaults = userDefaults
        self.hoverExitDelay = hoverExitDelay
        self.hoverExpandDelayOverride = hoverExpandDelay
        self.hoverCollapseDelayOverride = hoverCollapseDelay
        self.isTextEditingActive = isTextEditingActive
        self.activeSessionCountProvider = activeSessionCountProvider
        self.collapsedRingVisibleProvider = collapsedRingVisibleProvider
        self.mouseLocationProvider = mouseLocationProvider
        self.pinToggleFeedback = pinToggleFeedback
        self.observedShowSpriteWhenIdle = AppSettings.showSpriteWhenIdle(in: userDefaults)

        if startEventMonitors {
            setupEventMonitors()
        }
        if observeExternalState {
            setupObservers()
        }

        refreshIdleMode()
    }

    // Nonisolated: the isolated-deinit back-deploy shim aborts on macOS 15.
    nonisolated deinit {
        observerTokens.forEach { notificationCenter.removeObserver($0) }
        pendingHoverExitTask?.cancel()
        pendingHoverExpandTask?.cancel()
        pendingHoverCollapseTask?.cancel()
    }

    func updateGeometry(for screen: NSScreen) {
        let newNotchSize = screen.notchSize
        let screenFrame = screen.frame

        notchSize = newNotchSize
        screenHasNotch = screen.hasNotch
        systemNotchPath = screen.notchPath

        let notchCenterX = screenFrame.origin.x + screenFrame.width / 2
        let sideWidth = max(0, newNotchSize.height - 12) + 24
        let notchTotalWidth = newNotchSize.width + sideWidth

        notchRect = CGRect(
            x: notchCenterX - notchTotalWidth / 2,
            y: screenFrame.maxY - newNotchSize.height,
            width: notchTotalWidth,
            height: newNotchSize.height
        )

        compactNotchRect = Self.makeCompactNotchRect(notchSize: newNotchSize, notchRect: notchRect)

        visibleScreenHeight = screen.visibleFrame.height
        panelScale = AppSettings.expandedPanelScale(in: userDefaults)
            .resolved(visibleScreenHeight: visibleScreenHeight)
            .multiplier
        SettingsLayout.scale = panelScale

        let panelSize = NotchConstants.panelSize(scale: panelScale)
        panelRect = CGRect(
            x: notchCenterX - panelSize.width / 2,
            y: screenFrame.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )

        refreshIdleMode()
    }

#if DEBUG
    func setGeometryForTesting(
        notchSize: CGSize,
        notchRect: CGRect,
        panelRect: CGRect = .zero,
        systemNotchPath: CGPath? = nil
    ) {
        self.notchSize = notchSize
        self.notchRect = notchRect
        self.panelRect = panelRect
        self.systemNotchPath = systemNotchPath

        compactNotchRect = Self.makeCompactNotchRect(notchSize: notchSize, notchRect: notchRect)

        refreshIdleMode()
    }
#endif

    /// True while a full-screen app has the notch hidden; nothing opens it then.
    private(set) var isHiddenForFullScreen = false

    func setHiddenForFullScreen(_ hidden: Bool) {
        isHiddenForFullScreen = hidden
        if hidden { collapse() }
    }

    func expand() {
        guard !isExpanded, !isHiddenForFullScreen else { return }
        cancelPendingHoverExitTask()
        cancelPendingHoverExpandTask()
        cancelPendingHoverCollapseTask()
        hasCursorEnteredExpandedPanel = false
        setCollapsedHovered(false)
        isExpanded = true
        refreshIdleMode()
        notificationCenter.post(name: .mochiPanelExpansionDidChange, object: self)
    }

    func collapse() {
        guard isExpanded else { return }
        cancelPendingHoverExitTask()
        cancelPendingHoverExpandTask()
        cancelPendingHoverCollapseTask()
        hasCursorEnteredExpandedPanel = false
        isExpanded = false
        isPinned = false
        setCollapsedHovered(false)
        refreshIdleMode()
        notificationCenter.post(name: .mochiPanelExpansionDidChange, object: self)
    }

    func toggle() {
        if isExpanded {
            collapse()
        } else {
            expand()
        }
    }

    func togglePin() {
        isPinned.toggle()
        pinToggleFeedback()
        if isPinned {
            cancelPendingHoverCollapseTask()
        }
    }

    private func handleCollapsedHoverEntered() {
        cancelPendingHoverExitTask()
        guard !isExpanded else { return }
        setCollapsedHovered(true)
    }

    func handleCollapsedHoverExited() {
        guard !isExpanded, isCollapsedHovered else { return }
        scheduleHoverExit()
    }

    func handleMouseLocationChanged(_ location: CGPoint) {
        guard !isExpanded else { return }

        let trackingRect = isCollapsedHovered ? activeCollapsedRect : collapsedBaseRect
        if trackingRect.contains(location) {
            handleCollapsedHoverEntered()
        } else {
            handleCollapsedHoverExited()
        }
    }

    func refreshIdleMode() {
        cachedShouldUseCompactIdle = activeSessionCountProvider() == 0
            && (!AppSettings.showSpriteWhenIdle(in: userDefaults) || !collapsedRingVisibleProvider())
            // A loaded track keeps the waveform visible, including its paused baseline.
            && !(MusicService.shared.track != nil && MochiPreferences.bool(MochiPreferences.showMusicInNotchKey, in: userDefaults))
            // So do the timer and the volume level, when they show in the notch.
            && !(FocusTimer.shared.isVisible && MochiPreferences.bool(MochiPreferences.showTimerInNotchKey, in: userDefaults))
            && !((VolumeMonitor.shared.isShowing || BrightnessMonitor.shared.isShowing) && MochiPreferences.bool(MochiPreferences.showVolumeInNotchKey, in: userDefaults))
            && !BudgetAlertCenter.shared.isShowing
            && !(BatteryIndicator.shared.isShowing && MochiPreferences.bool(MochiPreferences.showBatteryInNotchKey, in: userDefaults))

        if !cachedShouldUseCompactIdle {
            cancelPendingHoverExitTask()
            setCollapsedMode(.normalCollapsed)
            resyncCollapsedHoverIfNeeded()
            return
        }

        if isExpanded {
            cancelPendingHoverExitTask()
            setCollapsedMode(.compactIdle)
            return
        }

        setCollapsedMode(.compactIdle)
        resyncCollapsedHoverIfNeeded()
    }

    func refreshIdleModeIfShowSpritePreferenceChanged() {
        let current = AppSettings.showSpriteWhenIdle(in: userDefaults)
        guard current != observedShowSpriteWhenIdle else { return }
        observedShowSpriteWhenIdle = current
        refreshIdleMode()
    }

    private func setupObservers() {
        observerTokens.append(
            notificationCenter.addObserver(
                forName: .sessionStoreActiveSessionCountDidChange,
                object: SessionStore.shared,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIdleMode()
                }
            }
        )

        observerTokens.append(
            notificationCenter.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIdleModeIfShowSpritePreferenceChanged()
                }
            }
        )
    }

    var isGlobalClickMonitorActiveForTesting: Bool { globalMouseDownMonitor?.isGlobalActive ?? false }
    var scrollMonitorScopeForTesting: EventMonitor.Scope? { scrollMonitor?.scope }

    private func setupEventMonitors() {
        let handleMouseDownEvent: (NSEvent) -> Void = { [weak self] event in
            let location = Self.screenLocation(from: event)
            Task { @MainActor in
                self?.handleMouseDown(at: location)
            }
        }
        mouseDownMonitor = EventMonitor(mask: .leftMouseDown, scope: .local, handler: handleMouseDownEvent)
        mouseDownMonitor?.start()
        globalMouseDownMonitor = EventMonitor(mask: .leftMouseDown, scope: .global, handler: handleMouseDownEvent)
        if isExpanded { globalMouseDownMonitor?.start() }

        // A two-finger swipe down over the closed notch opens it.
        scrollMonitor = EventMonitor(mask: .scrollWheel, scope: .local) { [weak self] event in
            guard event.window is NotchPanel, event.hasPreciseScrollingDeltas else { return }
            let location = Self.screenLocation(from: event)
            let phase = event.phase
            let momentumPhase = event.momentumPhase
            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            let inverted = event.isDirectionInvertedFromDevice
            Task { @MainActor in
                self?.handleScroll(
                    phase: phase,
                    momentumPhase: momentumPhase,
                    deltaX: deltaX,
                    deltaY: deltaY,
                    inverted: inverted,
                    at: location
                )
            }
        }
        scrollMonitor?.start()
    }

    /// Feeds trackpad scrolling over the closed notch to a swipe recognizer; swiping down expands the panel.
    func handleScroll(
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        deltaX: CGFloat,
        deltaY: CGFloat,
        inverted: Bool,
        at location: CGPoint
    ) {
        guard !isExpanded, !isHiddenForFullScreen, activeCollapsedRect.contains(location) else { return }
        let swipe = scrollSwipeRecognizer.feed(
            phase: phase,
            momentumPhase: momentumPhase,
            deltaX: deltaX,
            deltaY: deltaY,
            isDirectionInverted: inverted
        )
        if swipe == .down { expand() }
    }

    private static func screenLocation(from event: NSEvent) -> CGPoint {
        if let window = event.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        if let cgEvent = event.cgEvent {
            return cgEvent.unflippedLocation
        }
        return NSEvent.mouseLocation
    }

    private func handleMouseDown(at location: CGPoint) {
        if isExpanded {
            if !isPinned && !interactivePanelRect.contains(location) {
                collapse()
            }
        } else if activeCollapsedRect.contains(location) {
            expand()
        }
    }

#if DEBUG
    func handleMouseDownForTesting(at location: CGPoint) {
        handleMouseDown(at: location)
    }
#endif

    private func scheduleHoverExit() {
        cancelPendingHoverExitTask()
        if hoverExitDelay == .zero {
            setCollapsedHovered(false)
            return
        }

        pendingHoverExitTask = Task { [weak self, hoverExitDelay] in
            try? await Task.sleep(for: hoverExitDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                guard !self.isExpanded else { return }
                self.setCollapsedHovered(false)
            }
        }
    }

    private func cancelPendingHoverExitTask() {
        pendingHoverExitTask?.cancel()
        pendingHoverExitTask = nil
    }

    private var isExpandOnHoverEnabled: Bool {
        userDefaults.bool(forKey: AppSettings.expandOnHoverKey)
    }

    private func scheduleHoverExpand() {
        guard isExpandOnHoverEnabled, !isExpanded else { return }
        cancelPendingHoverExpandTask()
        if hoverExpandDelay == .zero {
            expandFromHoverIfStillEligible()
            return
        }

        let hoverExpandDelay = self.hoverExpandDelay
        pendingHoverExpandTask = Task { [weak self, hoverExpandDelay] in
            try? await Task.sleep(for: hoverExpandDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.expandFromHoverIfStillEligible()
            }
        }
    }

    private func expandFromHoverIfStillEligible() {
        guard isExpandOnHoverEnabled, !isExpanded, isCollapsedHovered else { return }
        guard activeCollapsedRect.contains(mouseLocationProvider()) else { return }
        expand()
    }

    private func cancelPendingHoverExpandTask() {
        pendingHoverExpandTask?.cancel()
        pendingHoverExpandTask = nil
    }

    func handleExpandedPanelHoverEntered() {
        guard isExpanded else { return }
        hasCursorEnteredExpandedPanel = true
        cancelPendingHoverCollapseTask()
    }

    func handleExpandedPanelHoverExited() {
        guard isExpanded, isExpandOnHoverEnabled, hasCursorEnteredExpandedPanel, !isPinned else { return }
        scheduleHoverCollapse()
    }

    private func scheduleHoverCollapse() {
        cancelPendingHoverCollapseTask()
        if hoverCollapseDelay == .zero {
            collapseFromHoverIfStillEligible()
            return
        }

        let hoverCollapseDelay = self.hoverCollapseDelay
        pendingHoverCollapseTask = Task { [weak self, hoverCollapseDelay] in
            try? await Task.sleep(for: hoverCollapseDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.collapseFromHoverIfStillEligible()
            }
        }
    }

    private func collapseFromHoverIfStillEligible() {
        guard isExpandOnHoverEnabled, isExpanded, !isPinned else { return }
        // Never fold up under a file that is being dragged onto the shelf.
        guard !FileShelfStore.shared.isDragActive else { return }
        if isTextEditingActive() {
            guard hoverCollapseDelay != .zero else { return }
            scheduleHoverCollapse()
            return
        }
        collapse()
    }

    private func cancelPendingHoverCollapseTask() {
        pendingHoverCollapseTask?.cancel()
        pendingHoverCollapseTask = nil
    }

    private func resyncCollapsedHoverIfNeeded() {
        guard isCollapsedHovered, !isExpanded else { return }
        handleMouseLocationChanged(mouseLocationProvider())
    }

    private func setCollapsedMode(_ newMode: CollapsedMode) {
        guard collapsedMode != newMode else { return }
        collapsedMode = newMode
    }

    private func setCollapsedHovered(_ newValue: Bool) {
        guard isCollapsedHovered != newValue else { return }
        isCollapsedHovered = newValue

        if newValue {
            scheduleHoverExpand()
        } else {
            cancelPendingHoverExpandTask()
        }
    }
}

extension Notification.Name {
    static let mochiPanelExpansionDidChange = Notification.Name("mochiPanelExpansionDidChange")
}
