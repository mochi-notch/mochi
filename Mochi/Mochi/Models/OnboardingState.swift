import Foundation

nonisolated enum OnboardingState {
    static let completedKey = "setupGuideCompleted"
    static let startedKey = "setupGuideStarted"

    enum Launch: Equatable {
        case firstInstall, resume, existingInstall, completed
        var shouldPresent: Bool { self == .firstInstall || self == .resume }
    }

    static func prepare(defaults: UserDefaults, bundleIdentifier: String) -> Launch {
        if defaults.bool(forKey: completedKey) { return .completed }
        if defaults.bool(forKey: startedKey) { return .resume }
        // Registered defaults do not count as user preferences. Existing installations keep their setup.
        let stored = defaults.persistentDomain(forName: bundleIdentifier) ?? [:]
        let userKeys = stored.keys.filter { !$0.hasPrefix("NS") && !$0.hasPrefix("Apple") }
        if !userKeys.isEmpty {
            defaults.set(true, forKey: completedKey)
            return .existingInstall
        }
        defaults.set(true, forKey: startedKey)
        return .firstInstall
    }
}
