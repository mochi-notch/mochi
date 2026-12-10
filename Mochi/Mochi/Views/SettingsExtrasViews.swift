import SwiftUI

/// A titled group in the settings list.
private struct SettingsGroupHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundColor(TerminalColors.dimmedText)
            .panelFont(.caption, weight: .semibold)
            .padding(.top, 4)
    }
}

/// A switch row backed by a Bool preference.
struct PreferenceToggleRow: View {
    let icon: String
    let title: LocalizedStringKey
    @AppStorage private var isOn: Bool
    var onChange: (Bool) -> Void = { _ in }

    init(icon: String, title: LocalizedStringKey, key: String, defaultValue: Bool = true, onChange: @escaping (Bool) -> Void = { _ in }) {
        self.icon = icon
        self.title = title
        _isOn = AppStorage(wrappedValue: defaultValue, key)
        self.onChange = onChange
    }

    var body: some View {
        Button {
            isOn.toggle()
            onChange(isOn)
        } label: {
            SettingsRowView(icon: icon, title: title) {
                ToggleSwitch(isOn: isOn)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Hover timing

struct HoverTimingSettingsView: View {
    @AppStorage(MochiPreferences.hoverOpenDelayKey) private var openDelay = MochiPreferences.defaultHoverOpenDelay
    @AppStorage(MochiPreferences.hoverCloseDelayKey) private var closeDelay = MochiPreferences.defaultHoverCloseDelay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsRowView(icon: "timer", title: "Hover Timing") {
                EmptyView()
            }
            HStack(spacing: 4) {
                ForEach(MochiPreferences.HoverPreset.allCases) { preset in
                    let selected = MochiPreferences.HoverPreset.matching(open: openDelay, close: closeDelay) == preset
                    Button {
                        openDelay = preset.delays.open
                        closeDelay = preset.delays.close
                    } label: {
                        Text(preset.title)
                            .foregroundColor(selected ? .black : TerminalColors.primaryText)
                            .panelFont(.caption, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(height: 22)
                            .background(Capsule().fill(selected ? MochiAccent.lavender : MochiFill.tertiary))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            delaySlider(title: "Open after", value: $openDelay, range: MochiPreferences.hoverOpenRange)
            delaySlider(title: "Close after", value: $closeDelay, range: MochiPreferences.hoverCloseRange)
        }
    }

    private func delaySlider(title: LocalizedStringKey, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundColor(TerminalColors.secondaryText)
                .panelFont(.caption)
                .frame(width: 62, alignment: .leading)
            Slider(
                value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int(($0 / 10).rounded() * 10) }),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .controlSize(.mini)
            .tint(MochiAccent.lavender)
            Text("\(value.wrappedValue) ms")
                .foregroundColor(TerminalColors.primaryText)
                .monospacedDigit()
                .panelFont(.caption, weight: .medium)
                .frame(width: 48, alignment: .trailing)
        }
    }
}

// MARK: - Closed notch

struct NotchContentSettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            SettingsGroupHeader(title: "Show in the closed notch")
            PreferenceToggleRow(icon: "speaker.wave.2", title: "Volume & Brightness", key: MochiPreferences.showVolumeInNotchKey)
            PreferenceToggleRow(icon: "waveform", title: "Music Waveform", key: MochiPreferences.showMusicInNotchKey)
            PreferenceToggleRow(icon: "timer", title: "Timer", key: MochiPreferences.showTimerInNotchKey)
            PreferenceToggleRow(icon: "battery.75percent", title: "Battery & Charging", key: MochiPreferences.showBatteryInNotchKey)
            PreferenceToggleRow(icon: "hand.raised", title: "Needs Approval", key: MochiPreferences.showApprovalInNotchKey)
            PreferenceToggleRow(icon: "gauge.with.dots.needle.67percent", title: "Usage Limit Warnings", key: MochiPreferences.usageAlertsEnabledKey)
            DailyBudgetRow()
        }
    }
}

/// A daily spending budget for Claude and Codex combined, in $5 steps. Zero turns it off.
struct DailyBudgetRow: View {
    @AppStorage(MochiPreferences.dailyBudgetUSDKey) private var budget = 0.0

    static let maximum = 200.0

    var body: some View {
        HStack(spacing: 8) {
            Text("Daily Budget")
                .foregroundColor(TerminalColors.secondaryText)
                .panelFont(.caption)
                .frame(width: 72, alignment: .leading)
            Slider(
                value: Binding(get: { min(budget, Self.maximum) }, set: { budget = ($0 / 5).rounded() * 5 }),
                in: 0...Self.maximum
            )
            .controlSize(.mini)
            .tint(MochiAccent.lavender)
            Text(budget > 0 ? BudgetAlert.money(budget) : String(localized: "Off"))
                .foregroundColor(TerminalColors.primaryText)
                .monospacedDigit()
                .panelFont(.caption, weight: .medium)
                .frame(width: 48, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Music

struct MusicSettingsView: View {
    @AppStorage(SpotifyService.integrationEnabledKey) private var musicEnabled = true
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            SettingsGroupHeader(title: "Music")
            Toggle("Spotify Integration", isOn: $musicEnabled)
                .onChange(of: musicEnabled) { _, enabled in
                    if enabled { SpotifyService.shared.start() } else { SpotifyService.shared.stop() }
                }
            // Off means no lyrics column and no requests to lrclib.net.
            PreferenceToggleRow(icon: "quote.bubble", title: "Lyrics from LRCLIB", key: MochiPreferences.showLyricsKey) { _ in
                LyricsService.shared.settingChanged()
            }
        }
    }
}

// MARK: - Volume keys

struct VolumeKeySettingsView: View {
    @ObservedObject private var interceptor = VolumeKeyInterceptor.shared
    @AppStorage(MochiPreferences.replaceVolumeHUDKey) private var replaceHUD = false

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            SettingsGroupHeader(title: "Volume & Brightness Keys")
            Button {
                if replaceHUD { interceptor.disable() } else { interceptor.enable() }
            } label: {
                SettingsRowView(icon: "speaker.badge.exclamationmark", title: "Replace macOS Volume & Brightness Pop-ups") {
                    ToggleSwitch(isOn: replaceHUD)
                }
            }
            .buttonStyle(.plain)

            if replaceHUD && interceptor.status == .needsPermission {
                Button(action: interceptor.openAccessibilitySettings) {
                    Text("Needs Accessibility permission. Open Settings ›")
                        .foregroundColor(MochiAccent.peach)
                        .panelFont(.caption, weight: .medium)
                        .padding(.leading, 28)
                }
                .buttonStyle(.plain)
            }

            PreferenceToggleRow(
                icon: "slider.horizontal.below.rectangle",
                title: "Fine Volume Steps",
                key: MochiPreferences.fineVolumeStepsKey,
                defaultValue: false
            )
            .disabled(!replaceHUD)
            .opacity(replaceHUD ? 1 : 0.45)
        }
        .onAppear { interceptor.applySetting() }
    }
}

// MARK: - Calendar

struct CalendarSettingsView: View {
    @ObservedObject private var calendarService = CalendarService.shared
    @State private var hiddenIDs = MochiPreferences.hiddenCalendarIDs()

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            SettingsGroupHeader(title: "Calendar")
            PreferenceToggleRow(icon: "sun.max", title: "All-Day Events", key: MochiPreferences.showAllDayEventsKey) { _ in
                calendarService.settingsChanged()
            }
            PreferenceToggleRow(icon: "calendar.badge.clock", title: "Week Starts on Monday", key: MochiPreferences.weekStartsOnMondayKey, defaultValue: false)

            if calendarService.access == .granted {
                calendarList
            } else {
                accessRow
            }
        }
    }

    private var calendarList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(calendarService.calendars) { info in
                calendarRow(info)
            }
        }
        .padding(.vertical, SettingsLayout.pickerInset)
        .background(TerminalColors.subtleBackground)
        .cornerRadius(8)
    }

    private func calendarRow(_ info: CalendarService.CalendarInfo) -> some View {
        let isShown = !hiddenIDs.contains(info.id)
        return Button {
            MochiPreferences.setCalendar(info.id, hidden: isShown)
            hiddenIDs = MochiPreferences.hiddenCalendarIDs()
            calendarService.settingsChanged()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(nsColor: info.color))
                    .frame(width: 8, height: 8)
                Text(info.title)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .panelFont(.footnote)
                Text(info.source)
                    .foregroundColor(TerminalColors.dimmedText)
                    .lineLimit(1)
                    .panelFont(.caption)
                Spacer()
                ToggleSwitch(isOn: isShown)
            }
            .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
            .padding(.vertical, SettingsLayout.pickerOptionVerticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var accessRow: some View {
        let notAsked = calendarService.access == .notAsked
        return Button {
            if notAsked { calendarService.requestAccess() } else { calendarService.openPrivacySettings() }
        } label: {
            SettingsRowView(icon: "calendar", title: "Choose Calendars") {
                Text(notAsked ? "Allow Access" : "Open Settings")
                    .foregroundColor(MochiAccent.lavender)
                    .panelFont(.caption, weight: .semibold)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Glass strength

struct GlassStrengthSettingsView: View {
    @AppStorage(MochiPreferences.glassStrengthKey) private var strength = MochiPreferences.defaultGlassStrength

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRowView(icon: "drop.halffull", title: "Glass Strength") {
                Text(strength < 0.05 ? "Solid" : "\(Int((strength * 100).rounded()))%")
                    .foregroundColor(TerminalColors.secondaryText)
                    .monospacedDigit()
                    .panelFont(.caption, weight: .medium)
            }
            HStack(spacing: 8) {
                Text("Solid")
                    .foregroundColor(TerminalColors.dimmedText)
                    .panelFont(.caption)
                Slider(value: $strength, in: 0...1)
                    .controlSize(.mini)
                    .tint(MochiAccent.lavender)
                Text("Glass")
                    .foregroundColor(TerminalColors.dimmedText)
                    .panelFont(.caption)
            }
            .padding(.leading, 28)
        }
    }
}
