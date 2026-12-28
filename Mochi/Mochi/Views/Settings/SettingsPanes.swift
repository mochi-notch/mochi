import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import os.log

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "SettingsPanes")

// MARK: - General

struct GeneralSettingsPane: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage(AppSettings.expandOnHoverKey) private var expandOnHover = true
    @AppStorage(MochiPreferences.hoverOpenDelayKey) private var openDelay = MochiPreferences.defaultHoverOpenDelay
    @AppStorage(MochiPreferences.hoverCloseDelayKey) private var closeDelay = MochiPreferences.defaultHoverCloseDelay
    @AppStorage(MochiPreferences.hapticsEnabledKey) private var hapticsEnabled = true
    @AppStorage(MochiPreferences.quietModeKey) private var quietMode = true
    @AppStorage(MochiPreferences.hideInFullScreenKey) private var hideInFullScreen = false
    @AppStorage(AppSettings.sleepRetirementKey) private var retirementRaw = SleepRetirement.fiveHours.rawValue
    @ObservedObject private var screens = ScreenSelector.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { launchAtLogin }, set: { _ in toggleLaunchAtLogin() })) {
                    SettingsRowLabel(title: "Launch at Login", symbol: "power", tint: Color(nsColor: .systemGreen))
                }
                Picker(selection: screenSelection) {
                    Text("Automatic").tag(-1)
                    ForEach(Array(screens.availableScreens.enumerated()), id: \.offset) { index, screen in
                        Text(screen.localizedName).tag(index)
                    }
                } label: {
                    SettingsRowLabel(title: "Screen", symbol: "display", tint: Color(nsColor: .systemBlue))
                }
                Picker(selection: $retirementRaw) {
                    ForEach(SleepRetirement.allCases) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                } label: {
                    SettingsRowLabel(title: "Retire Inactive Sessions", symbol: "moon.zzz.fill", tint: Color(nsColor: .systemIndigo))
                }
                .help("Remove finished sessions after this much inactivity. Working sessions and pending approvals stay visible.")
            }

            Section {
                Toggle(isOn: $expandOnHover) {
                    SettingsRowLabel(title: "Expand on Hover", symbol: "cursorarrow.motionlines", tint: Color(nsColor: .systemBlue))
                }
                Picker(selection: hoverPreset) {
                    ForEach(MochiPreferences.HoverPreset.allCases) { preset in
                        Text(preset.title).tag(Optional(preset))
                    }
                } label: {
                    SettingsRowLabel(title: "Hover Timing", symbol: "timer", tint: Color(nsColor: .systemTeal))
                }
                .pickerStyle(.segmented)
                delaySlider(title: "Open after", value: $openDelay, range: MochiPreferences.hoverOpenRange)
                delaySlider(title: "Close after", value: $closeDelay, range: MochiPreferences.hoverCloseRange)
            }

            Section {
                Toggle(isOn: $hapticsEnabled) {
                    SettingsRowLabel(title: "Haptic Feedback", symbol: "hand.tap.fill", tint: Color(nsColor: .systemOrange))
                }
                Toggle(isOn: $quietMode) {
                    SettingsRowLabel(title: "Stay Quiet When Sharing or in Focus", symbol: "moon.fill", tint: Color(nsColor: .systemIndigo))
                }
                Toggle(isOn: $hideInFullScreen) {
                    SettingsRowLabel(title: "Hide in Full Screen", symbol: "arrow.up.left.and.arrow.down.right", tint: Color(nsColor: .systemGray))
                }
                .onChange(of: hideInFullScreen) { _, _ in FullScreenMonitor.shared.update() }
            }
        }
        .formStyle(.grouped)
        .onAppear { screens.refreshScreens() }
    }

    private var screenSelection: Binding<Int> {
        Binding(
            get: {
                guard screens.selectionMode == .specificScreen else { return -1 }
                return screens.availableScreens.firstIndex { screens.isSelected($0) } ?? -1
            },
            set: { index in
                if screens.availableScreens.indices.contains(index) {
                    screens.selectScreen(screens.availableScreens[index])
                } else {
                    screens.selectAutomatic()
                }
                // The notch window moves to the newly chosen screen.
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            }
        )
    }

    private var hoverPreset: Binding<MochiPreferences.HoverPreset?> {
        Binding(
            get: { MochiPreferences.HoverPreset.matching(open: openDelay, close: closeDelay) },
            set: { preset in
                guard let preset else { return }
                openDelay = preset.delays.open
                closeDelay = preset.delays.close
            }
        )
    }

    private func delaySlider(title: LocalizedStringKey, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                SettingsValuePill(text: "\(value.wrappedValue) ms")
            }
            Slider(
                value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int(($0 / 10).rounded() * 10) }),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .labelsHidden()
        }
        .disabled(!expandOnHover)
    }

    private func toggleLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            logger.error("Failed to toggle launch at login: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Appearance

struct AppearanceSettingsPane: View {
    @AppStorage(AppSettings.islandBackgroundKey) private var backgroundRaw = IslandBackground.forest.rawValue
    @AppStorage(AppSettings.expandedPanelScaleKey) private var scaleRaw = ExpandedPanelScale.automatic.rawValue
    @AppStorage(MochiPreferences.glassStrengthKey) private var glassStrength = MochiPreferences.defaultGlassStrength
    @AppStorage(AppSettings.showSpriteWhenIdleKey) private var showSpriteWhenIdle = true
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @AppStorage(AppSettings.showGitBranchAndPullRequestKey) private var showGitBranchAndPullRequest = true
    @AppStorage(AppSettings.notchLeftContentKey) private var leftRaw = NotchSlotContent.ring.rawValue
    @AppStorage(AppSettings.notchRightContentKey) private var rightRaw = NotchSlotContent.latest.rawValue

    private var background: IslandBackground { IslandBackground.resolve(backgroundRaw) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $showGrassIsland) {
                    SettingsRowLabel(title: "Show Island", symbol: "leaf.fill", tint: Color(nsColor: .systemGreen))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
                    ForEach(IslandBackground.allCases) { option in
                        islandTile(option)
                    }
                }
                .padding(.vertical, 6)
                .disabled(!showGrassIsland)
                .opacity(showGrassIsland ? 1 : 0.5)
            } header: {
                Text("Island Background")
            } footer: {
                if background == .automatic {
                    Text("Cycles every 30 min")
                }
            }

            Section {
                Picker(selection: $scaleRaw) {
                    ForEach(ExpandedPanelScale.allCases) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                } label: {
                    SettingsRowLabel(title: "Panel Size", symbol: "arrow.up.left.and.arrow.down.right", tint: Color(nsColor: .systemBlue))
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SettingsRowLabel(title: "Glass Strength", symbol: "drop.halffull", tint: Color(nsColor: .systemCyan))
                        Spacer()
                        SettingsValuePill(text: glassStrength < 0.05 ? String(localized: "Solid") : "\(Int((glassStrength * 100).rounded()))%")
                    }
                    Slider(value: $glassStrength, in: 0...1) {
                        Text("Glass Strength")
                    } minimumValueLabel: {
                        Text("Solid").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Glass").font(.caption).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                }
            }

            Section {
                Picker(selection: slot(raw: leftRaw, fallback: .ring) { AppSettings.notchLeftContent = $0 }) {
                    slotOptions
                } label: {
                    SettingsRowLabel(title: "Notch Left", symbol: "rectangle.lefthalf.filled", tint: Color(nsColor: .systemIndigo))
                }
                Picker(selection: slot(raw: rightRaw, fallback: .latest) { AppSettings.notchRightContent = $0 }) {
                    slotOptions
                } label: {
                    SettingsRowLabel(title: "Notch Right", symbol: "rectangle.righthalf.filled", tint: Color(nsColor: .systemIndigo))
                }
            }

            Section {
                Toggle(isOn: $showSpriteWhenIdle) {
                    SettingsRowLabel(title: "Show Sprite When Idle", symbol: "pip.exit", tint: Color(nsColor: .systemPink))
                }
                Toggle(isOn: $showGitBranchAndPullRequest) {
                    SettingsRowLabel(title: "Show Git Branch & PR", symbol: "arrow.triangle.branch", tint: Color(nsColor: .systemGray))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var slotOptions: some View {
        ForEach(NotchSlotContent.pickerCases) { option in
            Text(option.displayName).tag(option)
        }
    }

    /// Writes through AppSettings, which swaps or clears the other side when the two would clash.
    private func slot(raw: String, fallback: NotchSlotContent, set: @escaping (NotchSlotContent) -> Void) -> Binding<NotchSlotContent> {
        Binding(get: { NotchSlotContent(rawValue: raw) ?? fallback }, set: set)
    }

    private func islandTile(_ option: IslandBackground) -> some View {
        let isSelected = background == option
        return Button {
            AppSettings.islandBackground = option
        } label: {
            VStack(spacing: 6) {
                islandPreview(option)
                    .frame(height: 52)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                                          lineWidth: isSelected ? 3 : 0.5)
                    }
                Text(option.displayName)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func islandPreview(_ option: IslandBackground) -> some View {
        if option == .automatic {
            HStack(spacing: 0) {
                ForEach(IslandBackground.terrains) { terrain in
                    IslandBackgroundView(background: terrain)
                }
            }
            .overlay {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.55), in: Circle())
            }
        } else {
            IslandBackgroundView(background: option)
        }
    }
}

// MARK: - Closed notch

struct ClosedNotchSettingsPane: View {
    @AppStorage(MochiPreferences.showVolumeInNotchKey) private var showVolume = true
    @AppStorage(MochiPreferences.showMusicInNotchKey) private var showMusic = true
    @AppStorage(MochiPreferences.showTimerInNotchKey) private var showTimer = true
    @AppStorage(MochiPreferences.showBatteryInNotchKey) private var showBattery = true
    @AppStorage(MochiPreferences.showApprovalInNotchKey) private var showApproval = true

    var body: some View {
        Form {
            Section("Show in the closed notch") {
                Toggle(isOn: $showApproval) {
                    SettingsRowLabel(title: "Needs Approval", symbol: "hand.raised.fill", tint: Color(nsColor: .systemOrange))
                }
                Toggle(isOn: $showBattery) {
                    SettingsRowLabel(title: "Battery & Charging", symbol: "bolt.fill", tint: Color(nsColor: .systemGreen))
                }
                Toggle(isOn: $showVolume) {
                    SettingsRowLabel(title: "Volume & Brightness", symbol: "speaker.wave.2.fill", tint: Color(nsColor: .systemPink))
                }
                Toggle(isOn: $showMusic) {
                    SettingsRowLabel(title: "Music Waveform", symbol: "waveform", tint: Color(nsColor: .systemRed))
                }
                Toggle(isOn: $showTimer) {
                    SettingsRowLabel(title: "Timer", symbol: "timer", tint: Color(nsColor: .systemOrange))
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sounds

struct SoundsSettingsPane: View {
    @AppStorage(AppSettings.isMutedKey) private var isMuted = false
    @AppStorage(MochiPreferences.uiSoundsKey) private var uiSounds = false
    @State private var selectedSound = AppSettings.notificationSoundSelection
    @State private var customSounds = AppSettings.customNotificationSounds
    @State private var drafts: [UUID: String] = [:]
    @State private var importErrorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { isMuted }, set: { _ in toggleMute() })) {
                    SettingsRowLabel(title: "Mute Sounds", symbol: isMuted ? "bell.slash.fill" : "bell.fill", tint: Color(nsColor: .systemRed))
                }
                Picker(selection: soundSelection) {
                    if !customSounds.isEmpty {
                        ForEach(customSounds) { sound in
                            Text(sound.displayName).tag(NotificationSoundSelection.custom(sound.id))
                        }
                        Divider()
                    }
                    ForEach(NotificationSound.displayOrder, id: \.self) { sound in
                        Text(sound.displayName).tag(NotificationSoundSelection.system(sound))
                    }
                } label: {
                    SettingsRowLabel(title: "Notification Sound", symbol: "speaker.wave.2.fill", tint: Color(nsColor: .systemPink))
                }
                Toggle(isOn: $uiSounds) {
                    SettingsRowLabel(title: "Interface Sounds", symbol: "speaker.wave.1.fill", tint: Color(nsColor: .systemBlue))
                }
            }

            Section {
                ForEach(customSounds) { sound in
                    HStack {
                        TextField("Name", text: draftBinding(for: sound))
                            .textFieldStyle(.plain)
                            .onSubmit { commitRename(sound.id) }
                        Spacer()
                        Button {
                            SoundService.shared.previewSound(.custom(sound.id))
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Play"))
                        Button(role: .destructive) {
                            delete(sound)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Delete"))
                    }
                }
                Button("Add", systemImage: "plus", action: addCustomSound)
            } header: {
                Text("Custom Sound")
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: commitRenames)
        .onWindowClose(perform: commitRenames)
        .alert("Sound Import Failed", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importErrorMessage ?? "")
        }
    }

    private var soundSelection: Binding<NotificationSoundSelection> {
        Binding(
            get: { selectedSound },
            set: { selection in
                selectedSound = selection
                AppSettings.notificationSoundSelection = selection
                SoundService.shared.previewSound(selection)
            }
        )
    }

    private func toggleMute() {
        AppSettings.toggleMute()
        selectedSound = AppSettings.notificationSoundSelection
    }

    private func draftBinding(for sound: CustomNotificationSound) -> Binding<String> {
        Binding(
            get: { drafts[sound.id] ?? sound.displayName },
            set: { drafts[sound.id] = $0 }
        )
    }

    private func commitRenames() {
        drafts.keys.forEach(commitRename)
    }

    private func commitRename(_ id: UUID) {
        guard let name = drafts.removeValue(forKey: id) else { return }
        AppSettings.renameCustomNotificationSound(id: id, displayName: name)
        customSounds = AppSettings.customNotificationSounds
    }

    private func delete(_ sound: CustomNotificationSound) {
        drafts[sound.id] = nil
        AppSettings.deleteCustomNotificationSound(id: sound.id)
        customSounds = AppSettings.customNotificationSounds
        selectedSound = AppSettings.notificationSoundSelection
    }

    private func addCustomSound() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let sound = try AppSettings.importCustomNotificationSound(from: url)
            customSounds = AppSettings.customNotificationSounds
            soundSelection.wrappedValue = .custom(sound.id)
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Shortcuts

struct ShortcutsSettingsPane: View {
    @State private var panelToggleShortcut = AppSettings.panelToggleShortcut
    @AppStorage(MochiPreferences.agentShortcutsEnabledKey) private var agentShortcuts = true

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    ShortcutRecorderView(
                        shortcut: panelToggleShortcut,
                        onBeginRecording: { GlobalShortcutService.shared.suspendShortcut() },
                        onCancelRecording: { GlobalShortcutService.shared.reloadShortcut() },
                        onReset: { update(.defaultTogglePanel) },
                        onShortcutChange: update
                    )
                } label: {
                    SettingsRowLabel(title: "Toggle Panel", symbol: "keyboard.fill", tint: Color(nsColor: .systemGray))
                }
            }

            Section {
                Toggle(isOn: $agentShortcuts) {
                    SettingsRowLabel(title: "Approval & Session Shortcuts", symbol: "command", tint: Color(nsColor: .systemBlue))
                }
                Group {
                    keyRow("Allow", keys: "⌃⌥↩")
                    keyRow("Deny", keys: "⌃⌥⌫")
                    keyRow("Previous approval", keys: "⌃⌥←")
                    keyRow("Next approval", keys: "⌃⌥→")
                }
                .disabled(!agentShortcuts)
            } footer: {
                Text("⌃⌥↩ Allow and ⌃⌥⌫ Deny while an approval shows. ⌃⌥← → step through approvals, or sessions.")
            }
        }
        .formStyle(.grouped)
        .onAppear { panelToggleShortcut = AppSettings.panelToggleShortcut }
    }

    private func keyRow(_ title: LocalizedStringKey, keys: String) -> some View {
        LabeledContent(title) {
            Text(verbatim: keys)
                .font(.system(.body, design: .rounded).weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.5)))
        }
    }

    private func update(_ shortcut: GlobalShortcut) {
        panelToggleShortcut = shortcut
        AppSettings.panelToggleShortcut = shortcut
        GlobalShortcutService.shared.reloadShortcut()
    }
}

// MARK: - Music

struct MusicSettingsPane: View {
    @AppStorage(MusicSource.spotify.integrationEnabledKey) private var spotifyEnabled = true
    @AppStorage(MusicSource.appleMusic.integrationEnabledKey) private var appleMusicEnabled = true
    @AppStorage(MochiPreferences.showLyricsKey) private var showLyrics = true
    @AppStorage(MochiPreferences.musicBarsFollowAudioKey) private var barsFollowAudio = false
    @ObservedObject private var musicLevels = MusicLevelService.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $spotifyEnabled) {
                    SettingsRowLabel(title: "Spotify", symbol: "music.note", tint: Color(nsColor: .systemGreen))
                }
                .onChange(of: spotifyEnabled) { _, enabled in MusicService.shared.setEnabled(enabled, for: .spotify) }
                Toggle(isOn: $appleMusicEnabled) {
                    SettingsRowLabel(title: "Apple Music", symbol: "music.note", tint: Color(nsColor: .systemPink))
                }
                .onChange(of: appleMusicEnabled) { _, enabled in MusicService.shared.setEnabled(enabled, for: .appleMusic) }
                // Off means no lyrics column and no requests to lrclib.net.
                Toggle(isOn: $showLyrics) {
                    SettingsRowLabel(title: "Lyrics from LRCLIB", symbol: "quote.bubble.fill", tint: Color(nsColor: .systemPurple))
                }
                .onChange(of: showLyrics) { _, _ in LyricsService.shared.settingChanged() }
            } footer: {
                Text("Lyrics lookups send the song title, artist, album, and length to LRCLIB.")
            }

            Section {
                Toggle(isOn: $barsFollowAudio) {
                    SettingsRowLabel(title: "Bars Follow the Music", symbol: "waveform", tint: Color(nsColor: .systemRed))
                }
                .onChange(of: barsFollowAudio) { _, _ in musicLevels.settingChanged() }
                if barsFollowAudio, musicLevels.status == .unavailable {
                    HStack {
                        Text("Mochi can't hear the music. Allow it under System Audio Recording, then play the song again.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } footer: {
                Text("Mochi listens to Spotify or Apple Music to move the bars. Nothing is recorded or saved. macOS asks for permission first, and may show a recording indicator while music plays.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Calendar

struct CalendarSettingsPane: View {
    @ObservedObject private var calendarService = CalendarService.shared
    @AppStorage(MochiPreferences.showAllDayEventsKey) private var showAllDay = true
    @AppStorage(MochiPreferences.weekStartsOnMondayKey) private var weekStartsOnMonday = false
    @State private var hiddenIDs = MochiPreferences.hiddenCalendarIDs()

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $showAllDay) {
                    SettingsRowLabel(title: "All-Day Events", symbol: "sun.max.fill", tint: Color(nsColor: .systemOrange))
                }
                .onChange(of: showAllDay) { _, _ in calendarService.settingsChanged() }
                Toggle(isOn: $weekStartsOnMonday) {
                    SettingsRowLabel(title: "Week Starts on Monday", symbol: "calendar.badge.clock", tint: Color(nsColor: .systemRed))
                }
            }

            Section("Choose Calendars") {
                if calendarService.access == .granted {
                    ForEach(calendarService.calendars) { info in
                        Toggle(isOn: shownBinding(for: info)) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(Color(nsColor: info.color))
                                    .frame(width: 10, height: 10)
                                Text(info.title)
                                Text(info.source)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    let notAsked = calendarService.access == .notAsked
                    LabeledContent("Calendar access is off") {
                        Button(notAsked ? "Allow Access" : "Open Settings") {
                            if notAsked { calendarService.requestAccess() } else { calendarService.openPrivacySettings() }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func shownBinding(for info: CalendarService.CalendarInfo) -> Binding<Bool> {
        Binding(
            get: { !hiddenIDs.contains(info.id) },
            set: { shown in
                MochiPreferences.setCalendar(info.id, hidden: !shown)
                hiddenIDs = MochiPreferences.hiddenCalendarIDs()
                calendarService.settingsChanged()
            }
        )
    }
}

// MARK: - Volume & brightness keys

struct VolumeKeysSettingsPane: View {
    @ObservedObject private var interceptor = VolumeKeyInterceptor.shared
    @AppStorage(MochiPreferences.replaceVolumeHUDKey) private var replaceHUD = false
    @AppStorage(MochiPreferences.fineVolumeStepsKey) private var fineSteps = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { replaceHUD }, set: { $0 ? interceptor.enable() : interceptor.disable() })) {
                    SettingsRowLabel(title: "Replace macOS Volume & Brightness Pop-ups", symbol: "speaker.badge.exclamationmark.fill", tint: Color(nsColor: .systemOrange))
                }
                if replaceHUD && interceptor.status == .needsPermission {
                    Button("Needs Accessibility permission. Open Settings ›", action: interceptor.openAccessibilitySettings)
                        .buttonStyle(.link)
                }
                Toggle(isOn: $fineSteps) {
                    SettingsRowLabel(title: "Fine Volume Steps", symbol: "slider.horizontal.below.rectangle", tint: Color(nsColor: .systemGray))
                }
                .disabled(!replaceHUD)
            }
        }
        .formStyle(.grouped)
        .onAppear { interceptor.applySetting() }
    }
}

// MARK: - Usage & budget

enum PanelUsageBadgeState: Equatable {
    case connected
    case setup

    var text: String {
        switch self {
        case .connected: String(localized: "Connected")
        case .setup: String(localized: "Set Up")
        }
    }

    var color: Color {
        switch self {
        case .connected: TerminalColors.green
        case .setup: TerminalColors.amber
        }
    }

    static func resolve(isClaudeUsageConnected: Bool, hasCodexUsageData: Bool) -> PanelUsageBadgeState {
        isClaudeUsageConnected || hasCodexUsageData ? .connected : .setup
    }
}

struct UsageSettingsPane: View {
    @AppStorage(AppSettings.mainUsageBarPeriodKey) private var periodRaw = MainUsageBarPeriod.session.rawValue
    @AppStorage(MochiPreferences.usageAlertsEnabledKey) private var usageAlerts = true
    @AppStorage(MochiPreferences.dailyBudgetUSDKey) private var budget = 0.0

    /// The slider tops out here, in $5 steps; zero turns the budget off.
    static let budgetMaximum = 200.0

    private var usageState: PanelUsageBadgeState {
        PanelUsageBadgeState.resolve(
            isClaudeUsageConnected: ClaudeUsageServices.shared.isAnyAccountConnected,
            hasCodexUsageData: CodexAccountStore.shared.hasUsageData
        )
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        SettingsStatusBadge(text: usageState.text, color: usageState.color)
                        if usageState == .setup {
                            Button("Set Up", action: connectUsage)
                        }
                    }
                } label: {
                    SettingsRowLabel(title: "Usage", symbol: "gauge.with.dots.needle.33percent", tint: Color(nsColor: .systemGreen))
                }
                Picker(selection: $periodRaw) {
                    ForEach(MainUsageBarPeriod.allCases) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                } label: {
                    SettingsRowLabel(title: "Main Usage Bar", symbol: "chart.bar.xaxis", tint: Color(nsColor: .systemBlue))
                }
            }

            Section {
                Toggle(isOn: $usageAlerts) {
                    SettingsRowLabel(title: "Usage Limit Warnings", symbol: "exclamationmark.triangle.fill", tint: Color(nsColor: .systemOrange))
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SettingsRowLabel(title: "Daily Budget", symbol: "dollarsign", tint: Color(nsColor: .systemGreen))
                        Spacer()
                        SettingsValuePill(text: budget > 0 ? BudgetAlert.money(budget) : String(localized: "Off"))
                    }
                    Slider(
                        value: Binding(get: { min(budget, Self.budgetMaximum) }, set: { budget = ($0 / 5).rounded() * 5 }),
                        in: 0...Self.budgetMaximum,
                        step: 5
                    )
                    .labelsHidden()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func connectUsage() {
        // Codex usage comes from its own service, independently of session hooks.
        Task { await CodexAccountStore.shared.refreshUsage() }
        if !ClaudeUsageServices.shared.isAnyAccountConnected, IntegrationCoordinator.shared.isProviderAvailable(for: .claude) {
            ClaudeUsageServices.shared.connectAndStartPolling()
        }
    }
}

// MARK: - About

struct AboutSettingsPane: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 88, height: 88)
                    Text(verbatim: "Mochi")
                        .font(.title2.weight(.semibold))
                    Text(AppVersion.display(in: Bundle.main.infoDictionary ?? [:]))
                        .foregroundStyle(.secondary)
                    Text("Free, open-source macOS notch companion · GPL-3.0-only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                Button {
                    SetupGuideController.shared.show()
                } label: {
                    SettingsRowLabel(title: "Setup Guide", symbol: "sparkles", tint: Color(nsColor: .systemPurple))
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://trymochi.org")!) {
                    SettingsRowLabel(title: "Website (trymochi.org)", symbol: "globe", tint: Color(nsColor: .systemIndigo))
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://trymochi.org/privacy")!) {
                    SettingsRowLabel(title: "Privacy Policy", symbol: "hand.raised", tint: Color(nsColor: .systemGreen))
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://github.com/mochi-notch/mochi")!) {
                    SettingsRowLabel(title: "Source Code", symbol: "chevron.left.forwardslash.chevron.right", tint: Color(nsColor: .systemGray))
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://github.com/mochi-notch/mochi/blob/main/LICENSE")!) {
                    SettingsRowLabel(title: "License (GPL-3.0-only)", symbol: "doc.text", tint: Color(nsColor: .systemBlue))
                }
                .buttonStyle(.plain)
                Link(destination: URL(string: "https://trymochi.org/licenses")!) {
                    SettingsRowLabel(title: "Third-Party Notices", symbol: "scroll", tint: Color(nsColor: .systemTeal))
                }
                .buttonStyle(.plain)
            }

            Section("Privacy & Credits") {
                Text("Mochi runs locally with no telemetry or analytics. Optional features connect to Spotify, Apple Music, LRCLIB lyrics, provider usage endpoints, GitHub releases, and your own Emotion Analysis API provider. Google Tasks sync is currently disabled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Built on Notchi by sk-ruban with notch inspiration from Claude Island. Uses Pierre file icons (Apache 2.0) and Lucide icons (ISC).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button(role: .destructive) {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("Quit Mochi")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
    }
}
