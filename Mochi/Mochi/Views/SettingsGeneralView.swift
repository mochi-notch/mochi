import ServiceManagement
import SwiftUI
import os.log

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "SettingsGeneralView")

struct SettingsGeneralView: View {
    @State private var panelToggleShortcut = AppSettings.panelToggleShortcut
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage(AppSettings.expandOnHoverKey) private var expandOnHover = true
    @AppStorage(AppSettings.isMutedKey) private var isMuted = false

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Button(action: { AppSettings.toggleMute() }) {
                SettingsRowView(icon: isMuted ? "bell.slash" : "bell", title: "Mute Sounds") {
                    ToggleSwitch(isOn: isMuted)
                }
            }
            .buttonStyle(.plain)

            SoundPickerView()

            PreferenceToggleRow(icon: "speaker.wave.1", title: "Interface Sounds", key: MochiPreferences.uiSoundsKey, defaultValue: false)

            SettingsRowView(icon: "keyboard", title: "Toggle Panel") {
                ShortcutRecorderView(
                    shortcut: panelToggleShortcut,
                    onBeginRecording: beginPanelShortcutRecording,
                    onCancelRecording: endPanelShortcutRecording,
                    onReset: resetPanelToggleShortcut,
                    onShortcutChange: updatePanelToggleShortcut
                )
            }

            PreferenceToggleRow(icon: "command", title: "Approval & Session Shortcuts", key: MochiPreferences.agentShortcutsEnabledKey)
            Text("⌃⌥↩ Allow and ⌃⌥⌫ Deny while an approval shows. ⌃⌥← → step through approvals, or sessions.")
                .foregroundColor(TerminalColors.dimmedText)
                .panelFont(.caption)
                .fixedSize(horizontal: false, vertical: true)

            ScreenPickerRow(screenSelector: ScreenSelector.shared)

            Divider().background(MochiFill.separator)

            Button(action: { expandOnHover.toggle() }) {
                SettingsRowView(icon: "cursorarrow.motionlines", title: "Expand on Hover") {
                    ToggleSwitch(isOn: expandOnHover)
                }
            }
            .buttonStyle(.plain)

            HoverTimingSettingsView()

            PreferenceToggleRow(icon: "hand.tap", title: "Haptic Feedback", key: MochiPreferences.hapticsEnabledKey)

            PreferenceToggleRow(icon: "moon", title: "Stay Quiet When Sharing or in Focus", key: MochiPreferences.quietModeKey)

            PreferenceToggleRow(
                icon: "arrow.up.left.and.arrow.down.right",
                title: "Hide in Full Screen",
                key: MochiPreferences.hideInFullScreenKey,
                defaultValue: false
            ) { _ in FullScreenMonitor.shared.update() }

            Button(action: toggleLaunchAtLogin) {
                SettingsRowView(icon: "power", title: "Launch at Login") {
                    ToggleSwitch(isOn: launchAtLogin)
                }
            }
            .buttonStyle(.plain)

            SleepRetirementSettingsView()

            Divider().background(MochiFill.separator)

            VolumeKeySettingsView()

            Divider().background(MochiFill.separator)

            NotchContentSettingsView()

            Divider().background(MochiFill.separator)

            MusicSettingsView()

            Divider().background(MochiFill.separator)

            CalendarSettingsView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            panelToggleShortcut = AppSettings.panelToggleShortcut
        }
    }

    private func toggleLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            logger.error("Failed to toggle launch at login: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func beginPanelShortcutRecording() {
        GlobalShortcutService.shared.suspendShortcut()
    }

    private func endPanelShortcutRecording() {
        GlobalShortcutService.shared.reloadShortcut()
    }

    private func updatePanelToggleShortcut(_ shortcut: GlobalShortcut) {
        panelToggleShortcut = shortcut
        AppSettings.panelToggleShortcut = shortcut
        GlobalShortcutService.shared.reloadShortcut()
    }

    private func resetPanelToggleShortcut() {
        updatePanelToggleShortcut(.defaultTogglePanel)
    }
}

private struct SleepRetirementSettingsView: View {
    @AppStorage(AppSettings.sleepRetirementKey) private var retirementRaw = SleepRetirement.fiveHours.rawValue

    var body: some View {
        SettingsRowView(icon: "moon.zzz", title: "Retire Inactive Sessions") {
            Picker("Retire Inactive Sessions", selection: $retirementRaw) {
                ForEach(SleepRetirement.allCases) { option in
                    Text(option.displayName).tag(option.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .help("Remove finished sessions after this much inactivity. Working sessions and pending approvals stay visible.")
        }
    }
}
