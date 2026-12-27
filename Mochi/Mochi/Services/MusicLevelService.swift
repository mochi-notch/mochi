import Combine
import Foundation

/// Lets the waveform follow the playing song, when the user turned that on. It listens only while
/// music plays and at least one waveform is on screen, and hands out nil whenever there is nothing
/// to follow, so the waveform falls back to its usual motion.
@MainActor
final class MusicLevelService: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = MusicLevelService()

    @Published private(set) var status = MusicListeningStatus.off

    private let listener: any MusicListening
    private let defaults: UserDefaults
    private let stopDelay: Duration
    private var viewers: Set<UUID> = []
    private var source: MusicSource?
    private var isListening = false
    private var stopTask: Task<Void, Never>?
    private var subscription: AnyCancellable?

    init(
        listener: any MusicListening = PlayerAudioListener(),
        defaults: UserDefaults = .standard,
        stopDelay: Duration = .seconds(2)
    ) {
        self.listener = listener
        self.defaults = defaults
        self.stopDelay = stopDelay
    }

    var levels: [Double]? { isListening ? listener.levels : nil }

    /// Never called while testing, so tests cannot trigger the macOS permission prompt.
    func start(music: MusicService = .shared) {
        subscription = music.$track
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in self?.trackChanged(to: track?.source) }
    }

    /// A new song is also a new chance for a player that could not be heard.
    func trackChanged(to source: MusicSource?) {
        self.source = source
        update()
    }

    func settingChanged() { update() }

    /// A waveform reports itself while it is on screen and moving.
    func setViewer(_ id: UUID, isWatching: Bool) {
        let changed = isWatching ? viewers.insert(id).inserted : viewers.remove(id) != nil
        if changed { update() }
    }

    private func update() {
        let isEnabled = MochiPreferences.bool(MochiPreferences.musicBarsFollowAudioKey, default: false, in: defaults)
        if isEnabled, let source, !viewers.isEmpty {
            stopTask?.cancel()
            stopTask = nil
            isListening = true
            listener.listen(to: source.bundleIdentifier) { [weak self] status in
                Task { @MainActor [weak self] in self?.statusChanged(to: status) }
            }
        } else if !isEnabled {
            stop()
        } else if isListening, stopTask == nil {
            // Opening the panel swaps one waveform for another, so wait before letting go.
            stopTask = Task { [weak self, stopDelay] in
                try? await Task.sleep(for: stopDelay)
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    private func stop() {
        stopTask?.cancel()
        stopTask = nil
        guard isListening else { return }
        isListening = false
        listener.stop()
    }

    private func statusChanged(to status: MusicListeningStatus) {
        // Keep saying that nothing was heard after the music pauses, so Settings can explain why.
        if status == .off, self.status == .unavailable,
           MochiPreferences.bool(MochiPreferences.musicBarsFollowAudioKey, default: false, in: defaults) { return }
        self.status = status
    }
}
