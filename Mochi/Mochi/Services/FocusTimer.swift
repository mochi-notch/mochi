import AppKit
import Combine

/// A simple countdown that lives in the notch. Started from the timer button in the panel header.
@MainActor
final class FocusTimer: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = FocusTimer()

    nonisolated static let presetMinutes = [5, 10, 15, 25, 45, 60]
    /// How long "Done" stays in the notch after the timer ends.
    nonisolated static let doneDisplaySeconds: TimeInterval = 8

    @Published private(set) var duration: TimeInterval = 0
    /// Set while counting down.
    @Published private(set) var endDate: Date?
    /// Set while paused.
    @Published private(set) var pausedRemaining: TimeInterval?
    /// Set for a few seconds after the timer runs out.
    @Published private(set) var finishedAt: Date?

    private var finishTask: Task<Void, Never>?
    private var doneTask: Task<Void, Never>?
    private let playsSound: Bool

    init(playsSound: Bool = NSClassFromString("XCTestCase") == nil) {
        self.playsSound = playsSound
    }

    var isRunning: Bool { endDate != nil }
    var isPaused: Bool { pausedRemaining != nil }
    var isActive: Bool { isRunning || isPaused }
    var isShowingDone: Bool { finishedAt != nil }
    /// Anything the closed notch should show.
    var isVisible: Bool { isActive || isShowingDone }

    func remaining(at date: Date = Date()) -> TimeInterval {
        if let pausedRemaining { return pausedRemaining }
        guard let endDate else { return 0 }
        return max(0, endDate.timeIntervalSince(date))
    }

    /// 1 when just started, 0 when done.
    func fractionRemaining(at date: Date = Date()) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining(at: date) / duration))
    }

    func start(minutes: Int, now: Date = Date()) {
        start(seconds: TimeInterval(minutes * 60), now: now)
    }

    func start(seconds: TimeInterval, now: Date = Date()) {
        clearDone()
        duration = seconds
        pausedRemaining = nil
        endDate = now.addingTimeInterval(seconds)
        scheduleFinish()
    }

    func pause(now: Date = Date()) {
        guard let endDate else { return }
        pausedRemaining = max(0, endDate.timeIntervalSince(now))
        self.endDate = nil
        finishTask?.cancel()
    }

    func resume(now: Date = Date()) {
        guard let pausedRemaining else { return }
        endDate = now.addingTimeInterval(pausedRemaining)
        self.pausedRemaining = nil
        scheduleFinish()
    }

    func cancel() {
        finishTask?.cancel()
        endDate = nil
        pausedRemaining = nil
        duration = 0
        clearDone()
    }

    func clearDone() {
        doneTask?.cancel()
        finishedAt = nil
    }

    /// Ends the countdown now, as if it ran out. Also used by tests.
    func finish(now: Date = Date()) {
        finishTask?.cancel()
        endDate = nil
        pausedRemaining = nil
        finishedAt = now
        // The soft cue when Interface Sounds is on; otherwise (or if it was held back) the usual chime,
        // so a timer never ends silently.
        if playsSound, !UISoundService.shared.play(.timerDone) {
            NSSound(named: "Glass")?.play()
        }
        doneTask?.cancel()
        doneTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.doneDisplaySeconds))
            guard !Task.isCancelled else { return }
            self?.finishedAt = nil
        }
    }

    private func scheduleFinish() {
        finishTask?.cancel()
        guard let endDate else { return }
        finishTask = Task { [weak self] in
            let delay = max(0, endDate.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// Opens the Clock app (for alarms, stopwatches and anything fancier).
    static func openClockApp() {
        let workspace = NSWorkspace.shared
        if let url = workspace.urlForApplication(withBundleIdentifier: "com.apple.clock") {
            workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else if let url = URL(string: "file:///System/Applications/Clock.app") {
            workspace.open(url)
        }
    }

    nonisolated static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
