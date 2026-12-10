/// Pages pushed inside the settings window's Providers pane.
enum SettingsScreen: Hashable {
    case codexAppearance
    case geminiAppearance
    case claudeAccount(id: String)
}
