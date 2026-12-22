import Foundation

/// The connection of a hook that may be waiting for an answer, so Mochi can tell when the hook is gone:
/// the agent was answered elsewhere, moved on, or was killed.
nonisolated final class HookConnection: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.mktaher.mochi.socket.hangup", qos: .userInitiated)

    private let clientSocket: Int32
    private let lock = NSLock()
    private var source: (any DispatchSourceRead)?
    private var isFinished = false

    init(clientSocket: Int32) {
        self.clientSocket = clientSocket
    }

    /// Calls `body` once if the hook closes its end before the connection is finished with.
    ///
    /// Watches the write side: hooks half-close after sending, so the read side is at its end from the start.
    /// Goes through a kqueue because `DispatchSource`'s write source doesn't report the hang-up.
    func onHangUp(_ body: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, source == nil else { return }

        let queueDescriptor = kqueue()
        guard queueDescriptor >= 0 else { return }
        var change = kevent(
            ident: UInt(bitPattern: Int(clientSocket)),
            filter: Int16(EVFILT_WRITE),
            flags: UInt16(EV_ADD | EV_CLEAR),
            fflags: 0,
            data: 0,
            udata: nil
        )
        guard kevent(queueDescriptor, &change, 1, nil, 0, nil) == 0 else {
            close(queueDescriptor)
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: queueDescriptor, queue: Self.queue)
        source.setEventHandler { [weak self] in
            var event = kevent()
            var noWait = timespec()
            guard kevent(queueDescriptor, nil, 0, &event, 1, &noWait) == 1,
                  event.flags & UInt16(EV_EOF) != 0,
                  let self, self.finish() else { return }
            body()
        }
        source.setCancelHandler { close(queueDescriptor) }
        self.source = source
        source.resume()
    }

    /// Stops watching. Call before closing the socket. False when it had already stopped.
    @discardableResult
    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        isFinished = true
        source?.cancel()
        source = nil
        return true
    }
}
