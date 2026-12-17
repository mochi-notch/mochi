import AppKit

final class EventMonitor {
    enum Scope {
        case local, global, both
    }

    let scope: Scope
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let mask: NSEvent.EventTypeMask
    private let handler: (NSEvent) -> Void

    var isGlobalActive: Bool { globalMonitor != nil }

    init(mask: NSEvent.EventTypeMask, scope: Scope = .both, handler: @escaping (NSEvent) -> Void) {
        self.mask = mask
        self.scope = scope
        self.handler = handler
    }

    // Nonisolated: the isolated-deinit back-deploy shim aborts on macOS 15.
    nonisolated deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    /// Idempotent: starting a running monitor does not install a second one.
    func start() {
        stop()
        if scope != .local {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                self?.handler(event)
            }
        }

        guard scope != .global else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handler(event)
            return event
        }
    }

    func stop() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }
}
