import Combine
import Foundation

/// Turns battery readings into a brief notch moment: plugging in, unplugging, a low-battery
/// warning, or reaching full. Hides itself after a few seconds, like the volume level.
@MainActor
final class BatteryIndicator: ObservableObject {
    static let shared = BatteryIndicator()

    @Published private(set) var isShowing = false
    @Published private(set) var event: BatteryEvent?
    @Published private(set) var percent = 0
    private(set) var lastChangedAt = Date.distantPast

    private let displayDuration: Duration
    private var lastReading: BatteryMonitor.Reading?
    private var hasBaseline = false
    private var hideTask: Task<Void, Never>?
    private var subscription: AnyCancellable?

    init(displayDuration: Duration = .seconds(3)) {
        self.displayDuration = displayDuration
    }

    /// Starts the battery monitor and listens to it. Safe to call more than once.
    func start(monitor: BatteryMonitor = .shared) {
        guard subscription == nil else { return }
        monitor.start()
        subscription = monitor.$reading.sink { [weak self] reading in
            self?.receive(reading)
        }
    }

    func receive(_ reading: BatteryMonitor.Reading?) {
        defer {
            lastReading = reading
            hasBaseline = true
        }
        guard hasBaseline, let event = BatteryEvent.event(from: lastReading, to: reading), let reading else { return }
        show(event, percent: reading.percent)
    }

    private func show(_ event: BatteryEvent, percent: Int) {
        self.event = event
        self.percent = percent
        lastChangedAt = Date()
        isShowing = true
        hideTask?.cancel()
        // Warnings linger a little longer than plug-in and unplug.
        let duration = event.isWarning ? displayDuration * 4 / 3 : displayDuration
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.isShowing = false
        }
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}
}
