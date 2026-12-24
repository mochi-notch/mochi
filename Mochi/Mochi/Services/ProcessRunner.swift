import Foundation

nonisolated struct ProcessResult: Equatable, Sendable {
    let status: Int32
    let output: Data
    /// False when something the command started still held its output open, so `output` may be cut short.
    var isOutputComplete = true
}

private nonisolated let killGrace: TimeInterval = 1
private nonisolated let eofGrace: TimeInterval = 1

/// Returns nil when the process can't launch, runs past `timeout` or is killed by a signal.
nonisolated func runProcess(
    executable: String,
    arguments: [String],
    environment: [String: String]? = nil,
    cwd: String? = nil,
    timeout: TimeInterval
) -> ProcessResult? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    // Setting nil would start the command with no environment at all, not with this app's own.
    if let environment {
        process.environment = environment
    }
    if let cwd {
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
    }

    let stdoutPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice

    let output = LockedDataBuffer()
    let sawEOF = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        if chunk.isEmpty {
            handle.readabilityHandler = nil
            sawEOF.signal()
        } else {
            output.append(chunk)
        }
    }
    process.terminationHandler = { _ in exited.signal() }

    do {
        try process.run()
    } catch {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        return nil
    }

    if exited.wait(timeout: .now() + timeout) == .timedOut {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        process.terminate()
        if exited.wait(timeout: .now() + killGrace) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + killGrace)
        }
        return nil
    }

    // A child that inherited the pipe can hold the write end open after
    // the main process exits, so EOF gets a grace period, not a blocking wait.
    let isOutputComplete = sawEOF.wait(timeout: .now() + eofGrace) == .success
    stdoutPipe.fileHandleForReading.readabilityHandler = nil

    // A signal's number would otherwise read as an exit status, and signal 4 as gh's auth-required status.
    guard process.terminationReason == .exit else { return nil }
    return ProcessResult(status: process.terminationStatus, output: output.data, isOutputComplete: isOutputComplete)
}

private nonisolated final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    var data: Data { lock.withLock { buffer } }

    func append(_ chunk: Data) {
        lock.withLock { buffer.append(chunk) }
    }
}

/// What a command wrote to stdout, or nil when it can't start, fails or outlives `commandTimeout`.
nonisolated func runProcessWithTimeout(
    executablePath: String,
    arguments: [String],
    environment: [String: String]? = nil,
    commandTimeout: TimeInterval
) -> Data? {
    let result = runProcess(executable: executablePath, arguments: arguments, environment: environment, timeout: commandTimeout)
    return result?.status == 0 ? result?.output : nil
}

nonisolated func extractAbsolutePath(from output: String) -> String? {
    output
        .split(separator: "\n")
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        .last { $0.hasPrefix("/") || $0.hasPrefix("~") }
}

/// The login shell first, then the system shells, each once.
nonisolated func shellCandidates(from environment: [String: String]) -> [String] {
    var seenShells: Set<String> = []
    return [environment["SHELL"], "/bin/zsh", "/bin/bash"]
        .compactMap { $0 }
        .filter { seenShells.insert($0).inserted }
}

/// What a resolver reads from the system while probing shells, replaceable in tests.
nonisolated struct ShellProbeTestHooks: Sendable {
    let environment: @Sendable () -> [String: String]
    let isExecutableFile: @Sendable (String) -> Bool
    let runProcess: @Sendable (
        _ executablePath: String,
        _ arguments: [String],
        _ environment: [String: String]?
    ) -> String?

    static func live(commandTimeout: TimeInterval) -> Self {
        Self(
            environment: { ProcessInfo.processInfo.environment },
            isExecutableFile: { path in
                FileManager.default.isExecutableFile(atPath: path)
            },
            runProcess: { executablePath, arguments, environment in
                // Whatever the exit status: a shell's startup files can leave a failing one behind a good answer.
                Mochi.runProcess(
                    executable: executablePath,
                    arguments: arguments,
                    environment: environment,
                    timeout: commandTimeout
                ).flatMap { String(data: $0.output, encoding: .utf8) }
            }
        )
    }
}
