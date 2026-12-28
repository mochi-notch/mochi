import SwiftUI

/// One page in the settings window's sidebar.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case closedNotch
    case sounds
    case music
    case calendar
    case volumeKeys
    case providers
    case usage
    case shortcuts
    case emotionAnalysis
    case providerHealth
    case updates
    case about

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .closedNotch: "Closed Notch"
        case .sounds: "Sounds"
        case .music: "Music"
        case .calendar: "Calendar"
        case .volumeKeys: "Volume & Brightness"
        case .providers: "Providers"
        case .usage: "Usage & Budget"
        case .shortcuts: "Shortcuts"
        case .emotionAnalysis: "Emotion Analysis"
        case .providerHealth: "Provider Health"
        case .updates: "Updates"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintbrush.fill"
        case .closedNotch: "rectangle.topthird.inset.filled"
        case .sounds: "speaker.wave.2.fill"
        case .music: "play.fill"
        case .calendar: "calendar"
        case .volumeKeys: "sun.max.fill"
        case .providers: "sparkles"
        case .usage: "gauge.with.dots.needle.67percent"
        case .shortcuts: "command"
        case .emotionAnalysis: "brain.head.profile"
        case .providerHealth: "stethoscope"
        case .updates: "arrow.down.circle.fill"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general, .about: Color(nsColor: .systemGray)
        case .appearance: Color(nsColor: .systemPurple)
        case .closedNotch: Color(nsColor: .systemIndigo)
        case .sounds: Color(nsColor: .systemPink)
        case .music, .calendar: Color(nsColor: .systemRed)
        case .volumeKeys: Color(nsColor: .systemOrange)
        case .providers: TerminalColors.claudeOrange
        case .usage: Color(nsColor: .systemGreen)
        case .shortcuts, .updates: Color(nsColor: .systemBlue)
        case .emotionAnalysis: Color(nsColor: .systemPink)
        case .providerHealth: Color(nsColor: .systemTeal)
        }
    }

    /// The sidebar's sections, top to bottom. A nil title draws no header.
    static let groups: [(title: LocalizedStringKey?, panes: [SettingsPane])] = [
        (nil, [.general]),
        ("Notch", [.appearance, .closedNotch, .sounds]),
        ("Live Activities", [.music, .calendar, .volumeKeys]),
        ("Agents", [.providers, .usage, .shortcuts, .emotionAnalysis, .providerHealth]),
        ("Mochi", [.updates, .about]),
    ]
}

/// Which pane is open, shared so other parts of Mochi can open the window on a given page.
@MainActor @Observable final class SettingsNavigation {
    static let shared = SettingsNavigation()

    var selection: SettingsPane = .general
    /// Sub-pages pushed inside the current pane, such as one provider's account settings.
    var path: [SettingsScreen] = []
    /// False once the window is closed; its views stay built until it opens again.
    var isWindowVisible = false
    /// Counts reopens that no app activation will announce.
    var activeReopenCount = 0

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func select(_ pane: SettingsPane) {
        selection = pane
        path = []
    }
}

struct SettingsWindowView: View {
    @Bindable private var navigation = SettingsNavigation.shared

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                ForEach(Array(SettingsPane.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group.panes) { pane in
                            Label {
                                Text(pane.title)
                            } icon: {
                                SettingsIconTile(symbol: pane.symbol, tint: pane.tint)
                            }
                            .tag(pane)
                        }
                    } header: {
                        if let title = group.title {
                            Text(title)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            NavigationStack(path: $navigation.path) {
                SettingsPaneView(pane: navigation.selection)
                    .navigationDestination(for: SettingsScreen.self) { screen in
                        SettingsSubScreenView(screen: screen)
                    }
            }
        }
        .toolbar(removing: .sidebarToggle)
        .frame(minWidth: 700, minHeight: 460)
        .pausedWhileSettingsClosed(navigation)
    }

    private var sidebarSelection: Binding<SettingsPane?> {
        Binding(
            get: { navigation.selection },
            set: { if let pane = $0 { navigation.select(pane) } }
        )
    }
}

/// The rounded, colored square behind a sidebar icon, as in System Settings.
struct SettingsIconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolRenderingMode(.monochrome)
            }
            .accessibilityHidden(true)
    }
}

private struct SettingsPaneView: View {
    let pane: SettingsPane

    var body: some View {
        content
            .navigationTitle(pane.title)
            .toolbar {
                let icon = ToolbarItem(placement: .navigation) {
                    SettingsIconTile(symbol: pane.symbol, tint: pane.tint, size: 24)
                }
                // macOS 26 draws a glass button shape behind toolbar items, which shows around the tile.
                if #available(macOS 26.0, *) {
                    icon.sharedBackgroundVisibility(.hidden)
                } else {
                    icon
                }
            }
            .id(pane)
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .general: GeneralSettingsPane()
        case .appearance: AppearanceSettingsPane()
        case .closedNotch: ClosedNotchSettingsPane()
        case .sounds: SoundsSettingsPane()
        case .music: MusicSettingsPane()
        case .calendar: CalendarSettingsPane()
        case .volumeKeys: VolumeKeysSettingsPane()
        case .providers: ProvidersSettingsPane()
        case .usage: UsageSettingsPane()
        case .shortcuts: ShortcutsSettingsPane()
        case .emotionAnalysis: SettingsCardPage { EmotionAnalysisSettingsView() }
        case .providerHealth: SettingsCardPage { ProviderHealthView() }
        case .updates: SettingsCardPage { AppUpdatesView() }
        case .about: AboutSettingsPane()
        }
    }
}

/// Pages pushed from the Providers pane.
private struct SettingsSubScreenView: View {
    let screen: SettingsScreen

    var body: some View {
        switch screen {
        case .claudeAccount(let id):
            SettingsCardPage { ClaudeAccountSettingsView(accountId: id) }
                .navigationTitle(Text(AgentProvider.claude.displayName))
        case .codexAppearance:
            SettingsCardPage { CodexAppearanceSettingsView() }
                .navigationTitle(Text(AgentProvider.codex.displayName))
        case .geminiAppearance:
            SettingsCardPage {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Mascot").panelFont(.footnote, weight: .medium)
                    CodexPetPickerView(provider: .gemini)
                }
            }
            .navigationTitle(Text(verbatim: "Antigravity / Gemini"))
        }
    }
}

/// Hosts one of Mochi's richer settings screens in a single card, matching the grouped form panes.
struct SettingsCardPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                )
                .padding(20)
        }
        .scrollIndicators(.automatic)
    }
}

/// A row label with a small colored icon tile, for rows inside the grouped panes.
struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SettingsIconTile(symbol: symbol, tint: tint, size: 20)
        }
    }
}

/// The small rounded value pill on the right of a slider row.
struct SettingsValuePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.5)))
            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}
