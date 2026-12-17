import Darwin
import Foundation

@MainActor
protocol ProcessExitWatching: AnyObject {
    /// Calls `onExit` once when `pid` exits. Watching a pid that is already watched does nothing.
    func watch(pid: Int32, onExit: @escaping @MainActor () -> Void)
    func stop(pid: Int32)
    func stopAll()
}

/// Reports process exits through kqueue process sources, so Mochi waits for the kernel instead of polling.
/// Works for any process the user owns, not only Mochi's children.
@MainActor
final class ProcessExitWatcher: ProcessExitWatching {
    private final class Watch {
        let token: UInt64
        let onExit: @MainActor () -> Void
        var source: DispatchSourceProcess?

        init(token: UInt64, onExit: @escaping @MainActor () -> Void) {
            self.token = token
            self.onExit = onExit
        }

        // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
        nonisolated deinit {}
    }

    private var watches: [Int32: Watch] = [:]
    private var nextToken: UInt64 = 0

    // The isolated-deinit back-deploy shim aborts on macOS 15. Releasing an un-cancelled source is safe;
    // its handlers hold only a weak reference back to this watcher.
    nonisolated deinit {}

    func watch(pid: Int32, onExit: @escaping @MainActor () -> Void) {
        guard pid > 0, watches[pid] == nil else { return }

        nextToken += 1
        let watch = Watch(token: nextToken, onExit: onExit)
        watches[pid] = watch

        if !Self.processExists(pid) {
            reportExitOnNextTurn(pid: pid, watch: watch)
            return
        }

        let token = watch.token
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.reportExit(pid: pid, token: token)
            }
        }
        watch.source = source
        source.resume()

        // The process may have exited between the check above and the source's registration,
        // in which case kqueue never delivers the exit.
        if !Self.processExists(pid) {
            reportExitOnNextTurn(pid: pid, watch: watch)
        }
    }

    func stop(pid: Int32) {
        watches.removeValue(forKey: pid)?.source?.cancel()
    }

    func stopAll() {
        watches.values.forEach { $0.source?.cancel() }
        watches.removeAll()
    }

    private func reportExitOnNextTurn(pid: Int32, watch: Watch) {
        let token = watch.token
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.reportExit(pid: pid, token: token)
            }
        }
    }

    private func reportExit(pid: Int32, token: UInt64) {
        // A stopped or replaced watch may still have a report queued.
        guard let watch = watches[pid], watch.token == token else { return }
        watches.removeValue(forKey: pid)
        watch.source?.cancel()
        watch.onExit()
    }

    private nonisolated static func processExists(_ pid: Int32) -> Bool {
        errno = 0
        return kill(pid, 0) == 0 || errno != ESRCH
    }
}
