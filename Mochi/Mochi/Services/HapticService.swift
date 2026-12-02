import AppKit
import Foundation

@MainActor
final class HapticService {
    static let shared = HapticService()

    private init() {}

    private var isEnabled: Bool {
        MochiPreferences.bool(MochiPreferences.hapticsEnabledKey)
    }

    /// A firmer tick for committed actions (Allow, a file drop), not for hovering.
    func playConfirm() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    func playToggle() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    func playSessionSelection() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func playNavigationTap() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
