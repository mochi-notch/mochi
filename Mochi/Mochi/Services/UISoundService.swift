import AppKit

/// Optional soft sounds for the panel's own events. Off by default.
@MainActor
final class UISoundService {
    static let shared = UISoundService()

    enum Cue: Hashable {
        case approvalArrived, timerDone, fileDropped

        fileprivate var soundName: String {
            switch self {
            case .approvalArrived: "Tink"
            case .timerDone: "Glass"
            case .fileDropped: "Pop"
            }
        }
    }

    private static let volume: Float = 0.35
    private static let cooldown: TimeInterval = 0.5

    private var lastPlayed: [Cue: Date] = [:]

    private init() {}

    /// The "Interface Sounds" setting.
    static var isEnabled: Bool {
        MochiPreferences.bool(MochiPreferences.uiSoundsKey, default: false)
    }

    /// Returns whether a sound actually played.
    @discardableResult
    func play(_ cue: Cue) -> Bool {
        guard Self.isEnabled, !AppSettings.isMuted else { return false }
        guard NSClassFromString("XCTestCase") == nil else { return false }
        guard !QuietModeDetector.shouldStayQuiet() else { return false }
        // The agent notification sound already announces an approval.
        if cue == .approvalArrived,
           AppSettings.notificationSoundSelection != .system(.none) {
            return false
        }

        let now = Date()
        if let last = lastPlayed[cue], now.timeIntervalSince(last) < Self.cooldown { return false }
        lastPlayed[cue] = now

        // A copy per play so overlapping sounds don't cut each other off.
        guard let sound = NSSound(named: NSSound.Name(cue.soundName))?.copy() as? NSSound else { return false }
        sound.volume = Self.volume
        return sound.play()
    }
}
