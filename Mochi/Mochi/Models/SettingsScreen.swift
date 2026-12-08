enum SettingsScreen: Equatable {
    case general
    case providerHealth
    case updates
    case appearance
    case emotionAnalysis
    case codexAppearance
    case geminiAppearance
    case claudeAccount(id: String)
}

enum SettingsBackAction: Equatable {
    case popScreen
    case exitSettings
}

extension SettingsScreen {
    static func backAction(for path: [SettingsScreen]) -> SettingsBackAction {
        path.isEmpty ? .exitSettings : .popScreen
    }
}
