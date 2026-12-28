import Foundation
import Observation

/// Settings added for the personal build: hover timing, what the closed notch shows,
/// haptics, full-screen hiding, the volume keys, the calendar and glass strength.
/// Each reads with its default when unset, so @AppStorage defaults in views must match.
nonisolated enum MochiPreferences {
    // MARK: Hover timing

    static let hoverOpenDelayKey = "hoverOpenDelayMs"
    static let hoverCloseDelayKey = "hoverCloseDelayMs"
    static let defaultHoverOpenDelay = 220
    static let defaultHoverCloseDelay = 350
    static let hoverOpenRange = 0...600
    static let hoverCloseRange = 0...1000

    enum HoverPreset: String, CaseIterable, Identifiable {
        case instant, quick, normal, relaxed
        var id: String { rawValue }

        var title: String {
            switch self {
            case .instant: String(localized: "Instant")
            case .quick: String(localized: "Quick")
            case .normal: String(localized: "Normal")
            case .relaxed: String(localized: "Relaxed")
            }
        }

        /// (open, close) in milliseconds.
        var delays: (open: Int, close: Int) {
            switch self {
            case .instant: (0, 150)
            case .quick: (120, 250)
            case .normal: (MochiPreferences.defaultHoverOpenDelay, MochiPreferences.defaultHoverCloseDelay)
            case .relaxed: (400, 600)
            }
        }

        static func matching(open: Int, close: Int) -> HoverPreset? {
            allCases.first { $0.delays.open == open && $0.delays.close == close }
        }
    }

    static func hoverOpenDelay(in defaults: UserDefaults = .standard) -> Duration {
        .milliseconds(clamped(integer(hoverOpenDelayKey, defaults, defaultHoverOpenDelay), hoverOpenRange))
    }

    static func hoverCloseDelay(in defaults: UserDefaults = .standard) -> Duration {
        .milliseconds(clamped(integer(hoverCloseDelayKey, defaults, defaultHoverCloseDelay), hoverCloseRange))
    }

    // MARK: Closed notch

    static let showVolumeInNotchKey = "showVolumeInNotch"
    static let showMusicInNotchKey = "showMusicInNotch"
    static let showTimerInNotchKey = "showTimerInNotch"
    static let showApprovalInNotchKey = "showApprovalInNotch"
    static let showBatteryInNotchKey = "showBatteryInNotch"

    // MARK: Music

    /// Look up synced lyrics on lrclib.net for the playing track. On unless turned off.
    static let showLyricsKey = "showLyrics"

    /// Move the waveform with the real sound (default off: macOS asks for System Audio Recording).
    static let musicBarsFollowAudioKey = "musicBarsFollowAudio"

    // MARK: Behaviour

    static let hapticsEnabledKey = "hapticsEnabled"
    /// Warn in the notch when a Claude or Codex usage window passes 80% and 95% (default on).
    static let usageAlertsEnabledKey = "usageAlertsEnabled"
    /// Warn once a day when combined Claude and Codex spend reaches this many dollars. 0 is off.
    static let dailyBudgetUSDKey = "dailyBudgetUSD"
    static let dailyBudgetRange: ClosedRange<Double> = 0...500

    static func dailyBudgetUSD(in defaults: UserDefaults = .standard) -> Double {
        min(max(defaults.double(forKey: dailyBudgetUSDKey), dailyBudgetRange.lowerBound), dailyBudgetRange.upperBound)
    }
    /// ⌃⌥↩ Allow, ⌃⌥⌫ Deny (only while an approval shows) and ⌃⌥← → to step through approvals or sessions.
    static let agentShortcutsEnabledKey = "agentShortcutsEnabled"
    static let hideInFullScreenKey = "hideInFullScreen"
    /// Stay quiet (default on): don't drop the panel down on its own while sharing the screen or in a Focus.
    static let quietModeKey = "quietDuringSharingAndFocus"
    /// Soft interface sounds (default off).
    static let uiSoundsKey = "uiSoundsEnabled"

    // MARK: Volume keys

    static let replaceVolumeHUDKey = "replaceVolumeHUD"
    static let fineVolumeStepsKey = "fineVolumeSteps"

    // MARK: Calendar

    static let hiddenCalendarIDsKey = "hiddenCalendarIDs"
    static let showAllDayEventsKey = "showAllDayEvents"
    static let weekStartsOnMondayKey = "weekStartsOnMonday"

    // MARK: Look

    static let glassStrengthKey = "glassStrength"
    static let defaultGlassStrength = 1.0

    // MARK: Helpers

    static func bool(_ key: String, default value: Bool = true, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    static func glassStrength(in defaults: UserDefaults = .standard) -> Double {
        min(1, max(0, defaults.object(forKey: glassStrengthKey) as? Double ?? defaultGlassStrength))
    }

    static func hiddenCalendarIDs(in defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: hiddenCalendarIDsKey) ?? [])
    }

    static func setCalendar(_ id: String, hidden: Bool, in defaults: UserDefaults = .standard) {
        var ids = hiddenCalendarIDs(in: defaults)
        if hidden { ids.insert(id) } else { ids.remove(id) }
        defaults.set(ids.sorted(), forKey: hiddenCalendarIDsKey)
    }

    private static func integer(_ key: String, _ defaults: UserDefaults, _ fallback: Int) -> Int {
        defaults.object(forKey: key) as? Int ?? fallback
    }

    private static func clamped(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Whether an agent is connected: installed on this Mac and switched on in Settings › Providers.
/// Anything for a provider that isn't connected stays out of the notch.
@MainActor
enum ProviderVisibility {
    private static var availability: [AgentProvider: Bool] = [:]
    /// Claude's last answer, shown again while a new one is on its way.
    private static var lastClaudeAnswer: Bool?
    private static var claudeCheckFailed = false
    private(set) static var pendingClaudeCheck: Task<Void, Never>?
    /// Views read this so they redraw when that answer arrives.
    private static let claudeAnswers = Answers()

    static func isShown(
        _ provider: AgentProvider,
        isEnabled: (AgentProvider) -> Bool = { AppSettings.areHooksEnabled(for: $0) },
        hasKnownAccount: () -> Bool = {
            ClaudeAccountStore.accountDirectoriesWithMochi().contains { FileManager.default.fileExists(atPath: $0.path) }
        }
    ) -> Bool {
        guard isEnabled(provider) else { return false }
        if let cached = availability[provider] { return cached }
        if provider == .claude {
            _ = claudeAnswers.count
            if ClaudeConfigDirectoryResolver.knownResolution == nil {
                return claudeWhileResolving(hasKnownAccount: hasKnownAccount)
            }
        }
        let available = IntegrationCoordinator.shared.installStatus(for: provider) != .providerUnavailable
        availability[provider] = available
        if provider == .claude { lastClaudeAnswer = available }
        return available
    }

    /// Call after Settings changes, so a newly installed agent is noticed.
    static func refresh() {
        availability.removeAll()
        claudeCheckFailed = false
    }

    static func forgetForTesting() {
        refresh()
        lastClaudeAnswer = nil
        pendingClaudeCheck = nil
    }

    /// Looks for Claude's folder off the main thread, since that can mean waiting on a login shell.
    private static func claudeWhileResolving(hasKnownAccount: () -> Bool) -> Bool {
        if pendingClaudeCheck == nil, !claudeCheckFailed {
            pendingClaudeCheck = Task {
                let resolution = await ClaudeConfigDirectoryResolver.resolveOffMain()
                pendingClaudeCheck = nil
                // Don't cache a guessed directory or keep retrying on every redraw.
                guard resolution.shouldCache else {
                    claudeCheckFailed = true
                    return
                }
                let available = HookInstaller.isClaudeAvailable(resolution: resolution)
                availability[.claude] = available
                lastClaudeAnswer = available
                claudeAnswers.count += 1
            }
        }
        return lastClaudeAnswer ?? hasKnownAccount()
    }

    @Observable final class Answers {
        var count = 0

        // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
        nonisolated deinit {}
    }
}
