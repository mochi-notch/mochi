import Foundation
import Darwin
import os.log

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "StateMachine")

@MainActor
@Observable
final class MochiStateMachine {
    static let shared = MochiStateMachine()

    let sessionStore = SessionStore.shared

    private var emotionDecayTimer: Task<Void, Never>?
    private var sleepRetirementTimer: Task<Void, Never>?
    private var emotionDecayInterval = EmotionState.decayInterval
    private var lastAntigravityStatusAt: [ProviderSessionKey: Double] = [:]
    private var pendingSyncTasks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var pendingPositionMarks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var pendingSessionStartTimes: [ProviderSessionKey: Date] = [:]
    private var emotionAnalysisTasks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var processMonitorTask: Task<Void, Never>?
    private var codexThreadMetadataMonitorTask: Task<Void, Never>?
    private var codexThreadMetadataMonitorInterval: Duration?
    private var codexThreadMetadataRefreshTask: Task<Void, Never>?
    private var codexCompactionSignalRefreshTask: Task<Void, Never>?
    private var codexCompactionSignalRefreshGeneration = 0
    private var lastCodexCompactionSignalRefreshAt: ContinuousClock.Instant?
    private var codexThreadMetadataImmediateRefreshKeys: Set<ProviderSessionKey> = []
    private var codexThreadMetadataAutoRefreshEnabled = true
    private var processMisses: [ProviderSessionKey: (pid: Int, time: ContinuousClock.Instant)] = [:]
    private var watchedProcessIds: Set<Int32> = []
    private var fileWatchers: [ProviderSessionKey: (source: DispatchSourceFileSystemObject, fd: Int32)] = [:]
    var handleClaudeUsageResumeTrigger: (ClaudeUsageResumeTrigger) -> Void = { trigger in
        ClaudeUsageServices.shared.handleClaudeResumeTrigger(trigger)
    }
    var isProcessAlive: (Int) -> Bool
    var processExitWatcher: any ProcessExitWatching = ProcessExitWatcher() {
        // The next refresh watches every monitored process with the new watcher.
        willSet {
            processExitWatcher.stopAll()
            watchedProcessIds.removeAll()
        }
    }
    var sleepRetirementAge: () -> TimeInterval? = MochiStateMachine.defaultSleepRetirementAge
    var analyzeEmotion: @MainActor (String) async -> (emotion: String, intensity: Double)? = { prompt in
        await EmotionAnalyzer.shared.analyze(prompt)
    }
    var onCodexSessionsEnded: () -> Void = {
        Task { await CodexUsageService.shared.refreshFromAPI() }
    }
    var onExternalHookEvent: ((HookEvent) -> Void)?
    var onTurnEnded: () -> Void = {}

    private static let syncDebounce: Duration = .milliseconds(100)
    private static let waitingClearGuard: TimeInterval = 2.0
    // Exit sources report most exits; this sweep catches any they miss, such as across sleep.
    private static let processMonitorInterval: Duration = .seconds(60)
    private static let codexThreadMetadataActiveMonitorInterval: Duration = .seconds(5)
    // Each poll spawns sqlite3; archive, delete and title changes on idle threads can wait longer.
    private static let codexThreadMetadataIdleMonitorInterval: Duration = .seconds(45)
    private nonisolated static let codexCompactionSignalRefreshDebounce: Duration = .milliseconds(150)
    private nonisolated static let codexCompactionSignalMinRefreshInterval: Duration = .seconds(2)
    // The system and display can each post a wake for the same resume.
    private static let processMissSeparation: Duration = .seconds(2)
    private static let sleepRetirementCheckInterval: Duration = .seconds(15)
    private static let defaultSleepRetirementAge: () -> TimeInterval? = {
        AppSettings.sleepRetirement.duration
    }
    private static let pendingSessionStartMaxAge: TimeInterval = 10 * 60

    private var wakeObserver: MochiWakeObserver?

    private init() {
        isProcessAlive = Self.defaultProcessAlive
        observeWake(on: .default)
    }

    /// Sweeps once on wake: exit sources can miss exits across sleep, and the fallback sweep is slow.
    func observeWake(on notificationCenter: NotificationCenter) {
        wakeObserver = MochiWakeObserver(center: notificationCenter) { [weak self] in
            self?.reconcileProcessLiveness()
        }
    }

    func handleEvent(_ event: HookEvent) {
        if event.provider == .gemini, let snapshot = event.antigravityStatus {
            guard snapshot.observedAt.isFinite,
                  snapshot.observedAt >= (lastAntigravityStatusAt[event.sessionKey] ?? 0) else { return }
            lastAntigravityStatusAt[event.sessionKey] = snapshot.observedAt
            AntigravityUsageService.shared.apply(snapshot)
            // Status-line snapshots describe the current CLI state, including idle transitions
            // that may happen after a Stop hook with outstanding background work.
            if let session = sessionStore.session(for: event.sessionKey) {
                let task: MochiTask
                switch snapshot.state {
                case "idle", "error": task = .idle
                case "reviewing", "authenticating": task = .waiting
                case "working", "tool_use", "initializing": task = .working
                default: return
                }
                if !(task == .idle && session.task == .sleeping),
                   session.task != task || session.isProcessing != (task == .working) {
                    session.updateProcessingState(isProcessing: task == .working)
                    session.updateTask(task)
                    session.resetSleepTimer()
                }
            }
            return
        }
        trimPendingSessionStartTimes()
        startSleepRetirementTimerIfNeeded()

        let transcriptPath = ConversationParser.resolvedTranscriptPath(
            for: event.provider,
            sessionId: event.rawSessionId,
            cwd: event.cwd,
            transcriptPath: event.transcriptPath
        )
        let isDone = event.status == "waiting_for_input"

        // WHY: SessionStart fires before there is any user-visible content for a
        // brand new chat. Track it immediately, but don't surface a blank session
        // until later events give us real prompt/reply/tool content.
        if event.event == .sessionStarted,
           sessionStore.session(for: event.sessionKey) == nil {
            pendingSessionStartTimes[event.sessionKey] = Date()

            switch event.provider {
            case .codex:
                refreshCodexSessionStartTracking(
                    sessionKey: event.sessionKey,
                    transcriptPath: transcriptPath,
                    isInteractive: event.interactive ?? true
                )
            default:
                if event.provider.capabilities.supportsUsageResumeTriggers {
                    handleClaudeUsageResumeTrigger(.sessionStart)
                }
            }

            return
        }

        let sessionStartTimeOverride = pendingSessionStartTimeOverride(for: event)
        let isNewSession = sessionStore.session(for: event.sessionKey) == nil
        let session = sessionStore.process(event, sessionStartTimeOverride: sessionStartTimeOverride)
        // A session that first appears mid-turn (revived after a dismissal, or seen after launch)
        // has no prompt event to start its transcript watcher.
        if isNewSession, session.isInteractive, let transcriptPath,
           ![.userPromptSubmitted, .stop, .sessionEnded].contains(event.event) {
            startFileWatcher(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
        }
        refreshProcessMonitoring()
        refreshCodexThreadMetadataMonitoring()
        scheduleInitialCodexThreadMetadataRefreshIfNeeded(for: event)

        if event.event != .sessionEnded, session.codexArchived {
            endClosedCodexSessions([session])
            return
        }

        switch event.event {
        case .userPromptSubmitted:
            if let transcriptPath {
                pendingPositionMarks[event.sessionKey] = Task {
                    let marked = await ConversationParser.shared.markCurrentPosition(
                        sessionKey: event.sessionKey,
                        transcriptPath: transcriptPath
                    )
                    applyReplyUsage(marked, for: event.sessionKey)
                }
            } else {
                pendingPositionMarks.removeValue(forKey: event.sessionKey)?.cancel()
            }

            if session.isInteractive, let transcriptPath {
                startFileWatcher(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            }

            // A new turn retires the previous prompt's mood, even when this prompt isn't analyzed.
            emotionAnalysisTasks.removeValue(forKey: event.sessionKey)?.cancel()
            if session.isInteractive,
               event.provider.capabilities.supportsPromptEmotionAnalysis,
               let prompt = event.userPrompt,
               !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !SessionStore.isLocalSlashCommand(prompt) {
                analyzeEmotion(of: prompt, for: session)
            }

            if session.isInteractive,
               event.provider.capabilities.supportsUsageResumeTriggers,
               !SessionStore.isLocalSlashCommand(event.userPrompt) {
                handleClaudeUsageResumeTrigger(.userPromptSubmit)
            }
            if event.provider == .gemini, !event.sessionKey.isRemote {
                Task { await AntigravityUsageService.shared.refreshFromCLI() }
            }

        case .preToolUse:
            if isDone, !event.suppressNotificationSound {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }

        case .permissionRequest:
            if !event.suppressNotificationSound,
               event.provider.capabilities.supportsPermissionPrompts || event.isWaitingForProviderAction {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }

        case .postToolUse:
            if let transcriptPath {
                scheduleFileSync(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            }

        case .sessionStarted:
            if event.provider == .codex {
                // WHY: Existing Codex sessions can emit SessionStart on resume,
                // and we still want to refresh the parser baseline/watcher even
                // though the visible session already exists.
                refreshCodexSessionStartTracking(
                    sessionKey: event.sessionKey,
                    transcriptPath: transcriptPath,
                    isInteractive: session.isInteractive
                )
            }

            if event.provider.capabilities.supportsUsageResumeTriggers {
                handleClaudeUsageResumeTrigger(.sessionStart)
            }

        case .stop:
            // A subagent finishing is not the chat finishing.
            if !event.suppressNotificationSound, !session.isSubagent {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }
            if event.provider == .gemini, !event.sessionKey.isRemote {
                Task { await AntigravityUsageService.shared.refreshFromCLI() }
            }
            onTurnEnded()
            stopFileWatcher(sessionKey: event.sessionKey)
            if let transcriptPath {
                scheduleFileSync(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            } else if let reply = event.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !reply.isEmpty {
                sessionStore.recordAssistantMessages(
                    [AssistantMessage(id: UUID().uuidString, text: reply, timestamp: Date())],
                    for: event.sessionKey
                )
            }

        case .sessionEnded:
            stopTrackingSession(event.sessionKey)
            return

        case .subagentStop:
            break  // The turn goes on, so there is nothing to announce.

        default:
            if isDone && session.task != .idle && !event.suppressNotificationSound {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }
        }

        session.resetSleepTimer()
        if !event.rawSessionId.hasPrefix("t3:") {
            onExternalHookEvent?(event)
        }
    }

    private func analyzeEmotion(of prompt: String, for session: SessionData) {
        let sessionKey = session.sessionKey
        emotionAnalysisTasks[sessionKey] = Task {
            let result = await analyzeEmotion(prompt)
            guard !Task.isCancelled else { return }
            emotionAnalysisTasks.removeValue(forKey: sessionKey)
            guard let result else { return }
            session.emotionState.recordEmotion(result.emotion, intensity: result.intensity, prompt: prompt)
            startEmotionDecayTimerIfNeeded()
        }
    }

    private func scheduleFileSync(sessionKey: ProviderSessionKey, transcriptPath: String) {
        pendingSyncTasks[sessionKey]?.cancel()
        pendingSyncTasks[sessionKey] = Task {
            await pendingPositionMarks[sessionKey]?.value

            try? await Task.sleep(for: Self.syncDebounce)
            guard !Task.isCancelled else { return }

            let result = await ConversationParser.shared.parseIncremental(
                sessionKey: sessionKey,
                transcriptPath: transcriptPath
            )

            applyParsedSessionEvents(result.events, for: sessionKey)

            if !result.messages.isEmpty {
                sessionStore.recordAssistantMessages(result.messages, for: sessionKey)
            }

            applyReplyUsage(result, for: sessionKey)

            reconcileFileSyncResult(
                result,
                for: sessionKey,
                hasActiveWatcher: fileWatchers[sessionKey] != nil
            )
            refreshCodexThreadMetadataMonitoring()

            pendingSyncTasks.removeValue(forKey: sessionKey)
        }
    }

    private func applyReplyUsage(_ result: ParseResult, for sessionKey: ProviderSessionKey) {
        if let isFastMode = result.isFastMode {
            sessionStore.session(for: sessionKey)?.updateFastMode(isFastMode)
        }
        if let contextTokens = result.contextTokens {
            sessionStore.session(for: sessionKey)?.updateContextTokens(contextTokens, peak: result.peakContextTokens)
        }
    }

    private func refreshCodexSessionStartTracking(
        sessionKey: ProviderSessionKey,
        transcriptPath: String?,
        isInteractive: Bool
    ) {
        guard let transcriptPath else { return }

        pendingPositionMarks[sessionKey] = Task {
            let marked = await ConversationParser.shared.markCurrentPosition(
                sessionKey: sessionKey,
                transcriptPath: transcriptPath
            )
            applyReplyUsage(marked, for: sessionKey)
        }

        if isInteractive {
            startFileWatcher(sessionKey: sessionKey, transcriptPath: transcriptPath)
        }
    }

    private func pendingSessionStartTimeOverride(for event: HookEvent) -> Date? {
        guard sessionStore.session(for: event.sessionKey) == nil else {
            return nil
        }

        return pendingSessionStartTimes.removeValue(forKey: event.sessionKey)
    }

    private func trimPendingSessionStartTimes(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Self.pendingSessionStartMaxAge)
        pendingSessionStartTimes = pendingSessionStartTimes.filter { _, startTime in
            startTime >= cutoff
        }
    }

    func applyParsedSessionEvents(_ events: [ParsedSessionEvent], for sessionKey: ProviderSessionKey) {
        guard !events.isEmpty,
              let session = sessionStore.session(for: sessionKey) else { return }

        for event in events {
            _ = sessionStore.process(
                HookEvent(
                    provider: session.provider,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: event.event,
                    status: event.status,
                    tool: event.tool,
                    toolInput: event.toolInput,
                    toolUseId: event.toolUseId,
                    userPrompt: nil,
                    permissionMode: nil,
                    interactive: session.isInteractive
                )
            )
        }
    }

    func reconcileFileSyncResult(_ result: ParseResult, for sessionKey: ProviderSessionKey, hasActiveWatcher: Bool) {
        guard let session = sessionStore.session(for: sessionKey) else { return }

        if !result.messages.isEmpty,
           session.isInteractive,
           hasActiveWatcher,
           session.task == .idle || session.task == .sleeping {
            session.updateTask(.working)
            session.updateProcessingState(isProcessing: true)
        }

        if result.interrupted && session.task == .working {
            session.updateTask(.idle)
            session.updateProcessingState(isProcessing: false)
        } else if session.task == .waiting,
                  session.pendingQuestions.isEmpty,
                  Date().timeIntervalSince(session.lastActivity) > Self.waitingClearGuard {
            session.updateTask(.working)
        }
    }

    private func reconcileProcessLiveness(at now: ContinuousClock.Instant = .now) {
        let trackedSessions = sessionStore.sessions.values.filter { $0.monitoredProcessId != nil }
        let trackedKeys = Set(trackedSessions.map(\.sessionKey))
        processMisses = processMisses.filter { trackedKeys.contains($0.key) }

        var endedSessions: [SessionData] = []

        for session in trackedSessions {
            guard let processId = session.monitoredProcessId else { continue }

            if isProcessAlive(processId) {
                processMisses.removeValue(forKey: session.sessionKey)
                continue
            }

            if let miss = processMisses[session.sessionKey], miss.pid == processId {
                if now - miss.time >= Self.processMissSeparation {
                    endedSessions.append(session)
                }
            } else {
                processMisses[session.sessionKey] = (processId, now)
            }
        }

        endSessionsWhoseProcessExited(endedSessions)
    }

    private func handleMonitoredProcessExit(_ processId: Int32) {
        let endedSessions = sessionStore.sessions.values.filter { $0.monitoredProcessId == Int(processId) }
        endSessionsWhoseProcessExited(endedSessions)
    }

    private func endSessionsWhoseProcessExited(_ sessions: [SessionData]) {
        for session in sessions {
            processMisses.removeValue(forKey: session.sessionKey)
            handleEvent(
                HookEvent(
                    provider: session.provider,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: .sessionEnded,
                    status: "ended",
                    interactive: session.isInteractive,
                    codexProcessId: session.codexProcessId,
                    codexOrigin: session.codexOrigin
                )
            )
        }

        refreshProcessMonitoring()
    }

    private func reconcileCodexThreadMetadata() {
        scheduleCodexThreadMetadataRefresh()
    }

    private func endClosedCodexSessions(_ sessions: [SessionData]) {
        for session in sessions {
            // WHY: Route archive/delete removal through the normal SessionEnd path so
            // watcher/parser/sound cleanup stays identical to a real end event.
            handleEvent(
                HookEvent(
                    provider: .codex,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: .sessionEnded,
                    status: "ended",
                    interactive: session.isInteractive,
                    codexProcessId: session.codexProcessId,
                    codexOrigin: session.codexOrigin
                )
            )
        }
    }

    func dismissSession(matchingStableId stableId: String) {
        guard let sessionKey = ProviderSessionKey(stableId: stableId) else { return }
        sessionStore.dismissSession(sessionKey)
        // A dismissed agent may still be working; its next event revives the card, which should
        // continue from here rather than replay the transcript.
        stopTrackingSession(sessionKey, keepingTranscriptPosition: true)
    }

    private func stopTrackingSession(_ sessionKey: ProviderSessionKey, keepingTranscriptPosition: Bool = false) {
        processMisses.removeValue(forKey: sessionKey)
        pendingSessionStartTimes.removeValue(forKey: sessionKey)
        codexThreadMetadataImmediateRefreshKeys.remove(sessionKey)
        stopFileWatcher(sessionKey: sessionKey)
        pendingSyncTasks.removeValue(forKey: sessionKey)?.cancel()
        pendingPositionMarks.removeValue(forKey: sessionKey)?.cancel()
        emotionAnalysisTasks.removeValue(forKey: sessionKey)?.cancel()
        SoundService.shared.clearCooldown(for: sessionKey)
        if !keepingTranscriptPosition {
            Task { await ConversationParser.shared.resetState(for: sessionKey) }
        }
        refreshProcessMonitoring()
        refreshCodexThreadMetadataMonitoring()
    }

    private func startFileWatcher(sessionKey: ProviderSessionKey, transcriptPath: String) {
        stopFileWatcher(sessionKey: sessionKey)

        let fd = open(transcriptPath, O_EVTONLY)
        guard fd >= 0 else {
            logger.warning("Could not open file for watching: \(transcriptPath)")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleFileSync(sessionKey: sessionKey, transcriptPath: transcriptPath)
            if sessionKey.provider == .codex {
                self.scheduleCodexCompactionSignalRefresh()
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        fileWatchers[sessionKey] = (source: source, fd: fd)
    }

    private func stopFileWatcher(sessionKey: ProviderSessionKey) {
        guard let watcher = fileWatchers.removeValue(forKey: sessionKey) else { return }
        watcher.source.cancel()
    }

    private func startEmotionDecayTimerIfNeeded() {
        guard emotionDecayTimer == nil else { return }
        let interval = emotionDecayInterval
        emotionDecayTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                var hasScoresLeft = false
                for session in sessionStore.sessions.values {
                    session.emotionState.decayAll()
                    hasScoresLeft = hasScoresLeft || session.emotionState.hasScores
                }
                // Idle until the next recorded emotion restarts the timer.
                guard hasScoresLeft else {
                    emotionDecayTimer = nil
                    return
                }
            }
        }
    }

    private func startSleepRetirementTimerIfNeeded() {
        guard sleepRetirementTimer == nil else { return }
        sleepRetirementTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sleepRetirementCheckInterval)
                guard let self, !Task.isCancelled else { return }
                retireLongSleepingSessions()
                // Idle until the next event restarts the timer.
                guard !sessionStore.sessions.isEmpty else {
                    sleepRetirementTimer = nil
                    return
                }
            }
        }
    }

    /// Dismisses finished sessions that have been inactive too long; like any dismissed session, the next event brings one back.
    func retireLongSleepingSessions(now: Date = Date()) {
        guard let age = sleepRetirementAge() else { return }
        // A chat waiting for its subagents is still in use.
        let retired = sessionStore.sessions.values.filter {
            $0.hasBeenInactive(for: age, now: now) && sessionStore.subagentCount(for: $0) == 0
        }
        for session in retired {
            dismissSession(matchingStableId: session.id)
        }
    }

    private func refreshProcessMonitoring() {
        refreshProcessExitWatches()
        let shouldMonitor = sessionStore.sessions.values.contains { $0.monitoredProcessId != nil }

        if shouldMonitor {
            guard processMonitorTask == nil else { return }
            processMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.processMonitorInterval)
                    guard !Task.isCancelled else { return }
                    self?.reconcileProcessLiveness()
                }
            }
        } else {
            processMonitorTask?.cancel()
            processMonitorTask = nil
            processMisses.removeAll()
        }
    }

    private func refreshProcessExitWatches() {
        let processIds = Set(sessionStore.sessions.values.compactMap { session -> Int32? in
            guard let processId = session.monitoredProcessId else { return nil }
            return Int32(exactly: processId)
        })

        for processId in watchedProcessIds.subtracting(processIds) {
            processExitWatcher.stop(pid: processId)
        }
        for processId in processIds.subtracting(watchedProcessIds) {
            processExitWatcher.watch(pid: processId) { [weak self] in
                self?.watchedProcessIds.remove(processId)
                self?.handleMonitoredProcessExit(processId)
            }
        }
        watchedProcessIds = processIds
    }

    private func refreshCodexThreadMetadataMonitoring() {
        let codexSessions = sessionStore.sessions.values.filter(\.isCodexThreadBacked)

        if !codexSessions.isEmpty {
            let interval = codexSessions.contains(where: \.isProcessing)
                ? Self.codexThreadMetadataActiveMonitorInterval
                : Self.codexThreadMetadataIdleMonitorInterval
            guard interval != codexThreadMetadataMonitorInterval else { return }

            let finishedTurn = codexThreadMetadataMonitorInterval == Self.codexThreadMetadataActiveMonitorInterval
            codexThreadMetadataMonitorTask?.cancel()
            codexThreadMetadataMonitorInterval = interval
            codexThreadMetadataMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled else { return }
                    self?.reconcileCodexThreadMetadata()
                }
            }
            // Codex often names a thread around the end of its first turn; don't make that wait for the idle poll.
            if finishedTurn, codexThreadMetadataAutoRefreshEnabled {
                scheduleCodexThreadMetadataRefresh()
            }
        } else {
            // Only the monitoring-to-idle transition means the last Codex session ended.
            let wasMonitoring = codexThreadMetadataMonitorTask != nil
            codexThreadMetadataMonitorTask?.cancel()
            codexThreadMetadataMonitorTask = nil
            codexThreadMetadataMonitorInterval = nil
            codexThreadMetadataRefreshTask?.cancel()
            codexThreadMetadataRefreshTask = nil
            cancelCodexCompactionSignalRefresh()
            codexThreadMetadataImmediateRefreshKeys.removeAll()
            if wasMonitoring {
                onCodexSessionsEnded()
            }
        }
    }

    private func scheduleInitialCodexThreadMetadataRefreshIfNeeded(for event: HookEvent) {
        guard codexThreadMetadataAutoRefreshEnabled,
              event.provider == .codex,
              event.transcriptPath != nil,
              !codexThreadMetadataImmediateRefreshKeys.contains(event.sessionKey) else {
            return
        }

        codexThreadMetadataImmediateRefreshKeys.insert(event.sessionKey)
        scheduleCodexThreadMetadataRefresh()
    }

    private func scheduleCodexThreadMetadataRefresh() {
        guard codexThreadMetadataRefreshTask == nil else { return }

        let requests = sessionStore.codexThreadMetadataRequests()
        guard !requests.isEmpty else {
            refreshCodexThreadMetadataMonitoring()
            return
        }

        codexThreadMetadataRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.codexThreadMetadataRefreshTask = nil }

            let compactionRequests = self.sessionStore.codexCompactionSignalRequests()
            if !compactionRequests.isEmpty {
                self.lastCodexCompactionSignalRefreshAt = .now
            }
            async let metadataUpdates = self.sessionStore.resolveCodexThreadMetadata(requests)
            async let compactionUpdates = self.sessionStore.resolveCodexCompactionSignals(compactionRequests)
            async let usageRefresh: Void = CodexUsageService.shared.refreshFromAPI()
            let updates = await metadataUpdates
            let signals = await compactionUpdates
            _ = await usageRefresh
            guard !Task.isCancelled else { return }

            let closedSessions = self.sessionStore.applyCodexThreadMetadata(updates)
            self.sessionStore.applyCodexCompactionSignals(signals)
            self.endClosedCodexSessions(closedSessions)
            self.refreshCodexThreadMetadataMonitoring()
        }
    }

    private func scheduleCodexCompactionSignalRefresh() {
        guard codexThreadMetadataAutoRefreshEnabled else { return }
        requestCodexCompactionSignalRefresh()
    }

    private func requestCodexCompactionSignalRefresh() {
        guard codexCompactionSignalRefreshTask == nil else { return }
        let sinceLastRefresh = lastCodexCompactionSignalRefreshAt.map { ContinuousClock.now - $0 }
        scheduleCodexCompactionSignalRefresh(after: Self.codexCompactionRefreshDelay(sinceLastRefresh: sinceLastRefresh))
    }

    nonisolated static func codexCompactionRefreshDelay(sinceLastRefresh: Duration?) -> Duration {
        guard let sinceLastRefresh, sinceLastRefresh < codexCompactionSignalMinRefreshInterval else {
            return codexCompactionSignalRefreshDebounce
        }
        return max(codexCompactionSignalRefreshDebounce, codexCompactionSignalMinRefreshInterval - sinceLastRefresh)
    }

    private func scheduleCodexCompactionSignalRefresh(after delay: Duration) {
        codexCompactionSignalRefreshGeneration += 1
        let generation = codexCompactionSignalRefreshGeneration
        codexCompactionSignalRefreshTask?.cancel()
        codexCompactionSignalRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            await self.refreshCodexCompactionSignals(generation: generation)
        }
    }

    private func refreshCodexCompactionSignals(generation: Int) async {
        let requests = sessionStore.codexCompactionSignalRequests()
        guard !requests.isEmpty else {
            clearCodexCompactionSignalRefreshTask(generation: generation)
            refreshCodexThreadMetadataMonitoring()
            return
        }

        lastCodexCompactionSignalRefreshAt = .now
        let signals = await sessionStore.resolveCodexCompactionSignals(requests)
        guard !Task.isCancelled else {
            clearCodexCompactionSignalRefreshTask(generation: generation)
            return
        }

        sessionStore.applyCodexCompactionSignals(signals)
        clearCodexCompactionSignalRefreshTask(generation: generation)
        refreshCodexThreadMetadataMonitoring()
    }

    private func clearCodexCompactionSignalRefreshTask(generation: Int) {
        guard generation == codexCompactionSignalRefreshGeneration else {
            return
        }

        codexCompactionSignalRefreshTask = nil
    }

    private func cancelCodexCompactionSignalRefresh() {
        codexCompactionSignalRefreshGeneration += 1
        codexCompactionSignalRefreshTask?.cancel()
        codexCompactionSignalRefreshTask = nil
    }

    private nonisolated static func defaultProcessAlive(_ processId: Int) -> Bool {
        guard processId > 0, processId <= Int(Int32.max) else { return false }

        errno = 0
        let result = kill(pid_t(processId), 0)
        return result == 0 || errno == EPERM
    }

    func resetTestingHooks() {
        handleClaudeUsageResumeTrigger = { trigger in
            ClaudeUsageServices.shared.handleClaudeResumeTrigger(trigger)
        }
        isProcessAlive = Self.defaultProcessAlive
        processExitWatcher = ProcessExitWatcher()
        analyzeEmotion = { prompt in
            await EmotionAnalyzer.shared.analyze(prompt)
        }
        emotionAnalysisTasks.values.forEach { $0.cancel() }
        emotionAnalysisTasks.removeAll()
        lastAntigravityStatusAt.removeAll()
        emotionDecayTimer?.cancel()
        emotionDecayTimer = nil
        sleepRetirementTimer?.cancel()
        sleepRetirementTimer = nil
        emotionDecayInterval = EmotionState.decayInterval
        onCodexSessionsEnded = {
            Task { await CodexUsageService.shared.refreshFromAPI() }
        }
        onExternalHookEvent = nil
        onTurnEnded = {}
        processMonitorTask?.cancel()
        processMonitorTask = nil
        codexThreadMetadataMonitorTask?.cancel()
        codexThreadMetadataMonitorTask = nil
        codexThreadMetadataMonitorInterval = nil
        codexThreadMetadataRefreshTask?.cancel()
        codexThreadMetadataRefreshTask = nil
        cancelCodexCompactionSignalRefresh()
        lastCodexCompactionSignalRefreshAt = nil
        codexThreadMetadataImmediateRefreshKeys.removeAll()
        codexThreadMetadataAutoRefreshEnabled = true
        processMisses.removeAll()
        pendingSessionStartTimes.removeAll()
        sleepRetirementAge = Self.defaultSleepRetirementAge
        observeWake(on: .default)
    }

#if DEBUG
    func reconcileProcessLivenessForTesting(at now: ContinuousClock.Instant = .now) {
        reconcileProcessLiveness(at: now)
    }

    func reconcileCodexThreadMetadataForTesting() {
        let closedSessions = sessionStore.refreshCodexThreadMetadataForTesting()
        sessionStore.refreshCodexCompactionSignalsForTesting()
        endClosedCodexSessions(closedSessions)
        refreshCodexThreadMetadataMonitoring()
    }

    var codexThreadMetadataMonitorIntervalForTesting: Duration? {
        codexThreadMetadataMonitorInterval
    }

    var isEmotionDecayTimerRunningForTesting: Bool {
        emotionDecayTimer != nil
    }

    func setEmotionDecayIntervalForTesting(_ interval: Duration) {
        emotionDecayInterval = interval
    }

    func setCodexThreadMetadataAutoRefreshEnabledForTesting(_ enabled: Bool) {
        codexThreadMetadataAutoRefreshEnabled = enabled
    }

    func requestCodexCompactionSignalRefreshForTesting() {
        requestCodexCompactionSignalRefresh()
    }

    func setPendingSessionStartTimeForTesting(_ startTime: Date, sessionKey: ProviderSessionKey) {
        pendingSessionStartTimes[sessionKey] = startTime
    }

    func pendingSessionStartTimeForTesting(sessionKey: ProviderSessionKey) -> Date? {
        pendingSessionStartTimes[sessionKey]
    }

    func hasFileWatcherForTesting(sessionKey: ProviderSessionKey) -> Bool {
        fileWatchers[sessionKey] != nil
    }

    /// Entries the state machine still holds for a session across its per-session maps.
    func retainedStateCountForTesting(sessionKey: ProviderSessionKey) -> Int {
        (fileWatchers[sessionKey] != nil ? 1 : 0)
            + (pendingSyncTasks[sessionKey] != nil ? 1 : 0)
            + (pendingPositionMarks[sessionKey] != nil ? 1 : 0)
            + (processMisses[sessionKey] != nil ? 1 : 0)
            + (pendingSessionStartTimes[sessionKey] != nil ? 1 : 0)
    }
#endif

}
