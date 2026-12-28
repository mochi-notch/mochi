import Foundation
import Darwin

nonisolated enum CodexPermissionMode {
    static let readOnly = "codexReadOnly"
    static let standard = "codexDefault"
    static let fullAccess = "codexFullAccess"

    static func resolve(
        collaborationMode: String? = nil,
        approvalsReviewer: String? = nil,
        sandboxPolicy: [String: Any]?
    ) -> String {
        if collaborationMode == "plan" { return "plan" }
        if approvalsReviewer == "auto_review" { return "auto" }
        switch sandboxPolicy?["type"] as? String {
        case "danger-full-access": return fullAccess
        case "read-only": return readOnly
        case "managed": return managedPolicyAllowsWrites(sandboxPolicy) ? standard : readOnly
        default: return standard
        }
    }

    private static func managedPolicyAllowsWrites(_ sandboxPolicy: [String: Any]?) -> Bool {
        guard let fileSystem = sandboxPolicy?["file_system"] as? [String: Any],
              let entries = fileSystem["entries"] as? [[String: Any]] else { return false }
        return entries.contains { ($0["access"] as? String) == "write" }
    }
}

nonisolated final class CodexPermissionModeReader: @unchecked Sendable {
    static let shared = CodexPermissionModeReader()

    private static let chunkSize = 256 * 1024
    private static let turnContextMarker = Data("\"type\":\"turn_context\"".utf8)
    private static let newline = UInt8(ascii: "\n")

    private struct CacheEntry {
        var scannedThrough: UInt64
        var mode: String?
        var requiresManualApproval = false
        var fileID: UInt64?
        var modification: String?
        var checkpoint = Data()
    }

    private let lock = NSLock()
    private var cache = BoundedCache<String, CacheEntry>(capacity: 200)
    private var bytesRead = 0

    func mode(forTranscriptAt path: String) -> String? {
        context(forTranscriptAt: path)?.mode
    }

    /// Only a known human reviewer can be intercepted. Unknown routing stays with Codex.
    func requiresManualApproval(forTranscriptAt path: String) -> Bool {
        context(forTranscriptAt: path)?.requiresManualApproval == true
    }

    private func context(forTranscriptAt path: String) -> CacheEntry? {
        guard !path.isEmpty, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var metadata = stat()
        guard fstat(handle.fileDescriptor, &metadata) == 0 else { return nil }
        let fileID = UInt64(metadata.st_ino)
        let modification = "\(metadata.st_mtimespec.tv_sec):\(metadata.st_mtimespec.tv_nsec)"

        let cached = lock.withLock { cache[path] }
        var entry: CacheEntry
        if let cached, cached.fileID == fileID, cached.modification == modification, cached.scannedThrough == size {
            return cached
        } else if let cached, cached.fileID == fileID, cached.scannedThrough < size,
                  read(handle, from: cached.scannedThrough - UInt64(cached.checkpoint.count), count: cached.checkpoint.count) == cached.checkpoint {
            entry = scanForward(handle, from: cached.scannedThrough, to: size, previous: cached)
        } else {
            entry = scanBackward(handle, size: size)
        }
        entry.fileID = fileID
        entry.modification = modification
        let count = Int(min(entry.scannedThrough, 256))
        entry.checkpoint = read(handle, from: entry.scannedThrough - UInt64(count), count: count)
        lock.withLock { cache[path] = entry }
        return entry
    }

    var cachedEntryCountForTesting: Int { lock.withLock { cache.count } }

    func bytesReadForTesting() -> Int {
        lock.withLock { bytesRead }
    }

    private func read(_ handle: FileHandle, from offset: UInt64, count: Int) -> Data {
        guard count > 0,
              (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: count) else { return Data() }
        lock.withLock { bytesRead += data.count }
        return data
    }

    private func scanForward(_ handle: FileHandle, from start: UInt64, to end: UInt64, previous: CacheEntry) -> CacheEntry {
        let data = read(handle, from: start, count: Int(end - start))
        guard let lastNewline = data.lastIndex(of: Self.newline) else {
            return CacheEntry(scannedThrough: start, mode: previous.mode, requiresManualApproval: previous.requiresManualApproval)
        }
        let complete = data[data.startIndex...lastNewline]
        var entry = Self.latestContext(inLines: complete.split(separator: Self.newline)) ?? previous
        entry.scannedThrough = start + UInt64(complete.count)
        return entry
    }

    private func scanBackward(_ handle: FileHandle, size: UInt64) -> CacheEntry {
        var end = size
        var fragments: [Data] = []
        var scannedThrough: UInt64 = 0
        while end > 0 {
            let start = end > UInt64(Self.chunkSize) ? end - UInt64(Self.chunkSize) : 0
            let chunk = read(handle, from: start, count: Int(end - start))
            guard chunk.count == Int(end - start) else { return CacheEntry(scannedThrough: 0, mode: nil) }

            var lines = chunk.split(separator: Self.newline, omittingEmptySubsequences: false)
            let suffix = lines.removeLast()
            if scannedThrough == 0 {
                // Ignore the unfinished record, even if it spans several chunks.
                if !lines.isEmpty { scannedThrough = end - UInt64(suffix.count) }
            } else if lines.isEmpty && start > 0 {
                fragments.append(suffix)
            } else {
                var line = Data(suffix)
                for fragment in fragments.reversed() { line.append(fragment) }
                fragments.removeAll()
                lines.append(line)
            }

            if start > 0, !lines.isEmpty {
                fragments.append(lines.removeFirst())
            }
            if var entry = Self.latestContext(inLines: lines) {
                entry.scannedThrough = scannedThrough
                return entry
            }
            end = start
        }
        return CacheEntry(scannedThrough: scannedThrough, mode: nil)
    }

    private static func latestContext(inLines lines: [Data]) -> CacheEntry? {
        lines.reversed().lazy.compactMap(parseTurnContext).first
    }

    private static func parseTurnContext(_ line: Data) -> CacheEntry? {
        guard line.range(of: turnContextMarker) != nil,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "turn_context",
              let payload = object["payload"] as? [String: Any] else { return nil }
        let mode = CodexPermissionMode.resolve(
            collaborationMode: (payload["collaboration_mode"] as? [String: Any])?["mode"] as? String,
            approvalsReviewer: payload["approvals_reviewer"] as? String,
            sandboxPolicy: payload["sandbox_policy"] as? [String: Any]
        )
        return CacheEntry(
            scannedThrough: 0,
            mode: mode,
            requiresManualApproval: payload["approvals_reviewer"] as? String == "user"
                && payload["approval_policy"] as? String != "never"
        )
    }
}
