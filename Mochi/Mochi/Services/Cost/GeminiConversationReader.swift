import Foundation
import SQLite3

nonisolated struct GeminiUsageRecord: Equatable, Sendable {
    let date: Date
    let model: String
    let input: Int
    let cacheRead: Int
    let output: Int
}

nonisolated enum GeminiConversationReader {
    enum Outcome: Equatable {
        /// Locked or damaged right now, so earlier totals stand.
        case unreadable
        /// Readable, but without valid usage, which includes a format Mochi doesn't know.
        case noUsage
        case complete
    }

    private static let busyTimeoutMs: Int32 = 1000
    /// 2024-01-01T00:00:00Z
    private static let minUnixTimestamp: UInt64 = 1_704_067_200
    private static let maxFutureSkewSeconds: TimeInterval = 86_400
    private static let maxTokenCount: UInt64 = 100_000_000
    /// Real replies reach about 1 MB and steps about 25 KB; anything far beyond that is skipped unread.
    static let maxReplyBytes = 16 * 1024 * 1024
    private static let maxStepBytes = 1024 * 1024
    private static let maxStepCount = 1_000_000
    private static let maxModelNameBytes = 256
    /// Far more models than one conversation uses; damaged data could name millions.
    static let maxModelCount = 64

    /// Hands over each reply since `since` as it is read, so a long history never sits in memory.
    /// Only a `.complete` outcome makes the replies handed over valid; discard them otherwise.
    static func read(_ url: URL, now: Date, since: Date = .distantPast,
                     onRecord: (GeminiUsageRecord) -> Void) -> Outcome {
        let isInUse = FileManager.default.fileExists(atPath: url.path + "-shm")
        // Reading the file alone would miss replies still in its log, so wait until Antigravity opens it again.
        if !isInUse, hasUnmergedLog(url) { return .unreadable }
        let uri = databaseURI(for: url, isInUse: isInUse)
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer {
            if let db { sqlite3_close(db) }
        }
        guard openResult == SQLITE_OK, let handle = db else { return .unreadable }

        sqlite3_busy_timeout(handle, busyTimeoutMs)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, Int32(maxReplyBytes))

        // Hold a single read snapshot across steps and gen_metadata so concurrent WAL writes
        // cannot make a reply reference a step that was not yet visible.
        guard sqlite3_exec(handle, "BEGIN;", nil, nil, nil) == SQLITE_OK else { return .unreadable }
        defer { _ = sqlite3_exec(handle, "ROLLBACK;", nil, nil, nil) }

        // The first read of the file: fails for a damaged or locked one.
        guard sqlite3_exec(handle, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK else { return .unreadable }
        guard canPrepare(stepsQuery, in: handle), canPrepare(repliesQuery, in: handle) else { return .noUsage }

        guard let stepTimes = readStepTimestamps(from: handle) else { return .unreadable }
        var hasOutput = false
        var hasInput = false
        var models: Set<String> = []
        let didFinish = readGenMetadata(from: handle, stepTimes: stepTimes, now: now) { record in
            guard models.count <= maxModelCount else { return }
            models.insert(record.model)
            guard models.count <= maxModelCount else { return }
            hasOutput = hasOutput || record.output > 0
            hasInput = hasInput || record.input + record.cacheRead > 0
            if record.date >= since { onRecord(record) }
        }
        guard didFinish else { return .unreadable }
        guard models.count <= maxModelCount else { return .noUsage }
        // One reply can lack input or output, but a whole conversation without either means the fields moved.
        return hasOutput && hasInput ? .complete : .noUsage
    }

    /// Neither mode can create or change a file, even if Antigravity quits before the database opens:
    /// `readonly_shm` never makes a new index file, and `immutable` reads only the database itself.
    static func databaseURI(for url: URL, isInUse: Bool) -> String {
        URL(fileURLWithPath: url.path).absoluteString + (isInUse ? "?readonly_shm=1" : "?immutable=1")
    }

    private static let stepsQuery = "SELECT idx, \(blob("metadata", upTo: maxStepBytes)) FROM steps"
    private static let repliesQuery = "SELECT \(blob("data", upTo: maxReplyBytes)) FROM gen_metadata"

    /// Null for an oversized value. SQLite knows a blob's length without loading it.
    private static func blob(_ column: String, upTo maxBytes: Int) -> String {
        "CASE WHEN typeof(\(column)) = 'blob' THEN CASE WHEN length(\(column)) <= \(maxBytes) THEN \(column) END END"
    }

    private static func hasUnmergedLog(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")
        return (attributes?[.size] as? Int64 ?? 0) > 0
    }

    /// False when a table or column is missing.
    private static func canPrepare(_ query: String, in db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        return sqlite3_prepare_v2(db, query, -1, &stmt, nil) != SQLITE_ERROR
    }

    private static func readStepTimestamps(from db: OpaquePointer) -> [UInt64: UInt64]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, stepsQuery, -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        var timestamps: [UInt64: UInt64] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return nil }

            let rawIdx = sqlite3_column_int64(stmt, 0)
            guard rawIdx >= 0,
                  let blob = readBlob(stmt, column: 1, maxBytes: maxStepBytes),
                  let outer = ProtobufFields(blob),
                  let innerData = outer.bytes(1),
                  let inner = ProtobufFields(innerData),
                  let ts = inner.varint(1) else { continue }
            guard timestamps.count < maxStepCount else { return [:] }
            timestamps[UInt64(rawIdx)] = ts
        }
        return timestamps
    }

    /// False when reading stopped before the last reply.
    private static func readGenMetadata(from db: OpaquePointer,
                                        stepTimes: [UInt64: UInt64],
                                        now: Date,
                                        onRecord: (GeminiUsageRecord) -> Void) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, repliesQuery, -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return false }
        defer { sqlite3_finalize(stmt) }

        let maxTimestamp = now.timeIntervalSince1970 + maxFutureSkewSeconds
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return true }
            guard rc == SQLITE_ROW else { return false }

            autoreleasepool {
                guard let blob = readBlob(stmt, column: 0, maxBytes: maxReplyBytes),
                      let record = parseRecord(blob, stepTimes: stepTimes, maxTimestamp: maxTimestamp) else { return }
                onRecord(record)
            }
        }
    }

    private static func parseRecord(_ data: Data,
                                    stepTimes: [UInt64: UInt64],
                                    maxTimestamp: TimeInterval) -> GeminiUsageRecord? {
        guard let outer = ProtobufFields(data),
              let innerData = outer.bytes(1),
              let inner = ProtobufFields(innerData),
              let usageData = inner.bytes(4),
              let usage = ProtobufFields(usageData),
              let modelData = inner.bytes(19),
              modelData.count <= maxModelNameBytes,
              let model = String(data: modelData, encoding: .utf8),
              !model.isEmpty else { return nil }

        guard let input = usage.count(2),
              let output = usage.count(3),
              let cacheRead = usage.count(5),
              let thinking = usage.count(9),
              let response = usage.count(10),
              input <= maxTokenCount,
              cacheRead <= maxTokenCount,
              output <= maxTokenCount,
              thinking <= maxTokenCount,
              response <= maxTokenCount,
              output == thinking + response,
              input > 0 || cacheRead > 0 || output > 0 else { return nil }

        let stepIndices = outer.varints(2)
        guard let minTimestamp = stepIndices.compactMap({ stepTimes[$0] }).min(),
              minTimestamp >= minUnixTimestamp,
              Double(minTimestamp) <= maxTimestamp else { return nil }

        return GeminiUsageRecord(
            date: Date(timeIntervalSince1970: TimeInterval(minTimestamp)),
            model: model,
            input: Int(input),
            cacheRead: Int(cacheRead),
            output: Int(output)
        )
    }

    private static func readBlob(_ stmt: OpaquePointer, column: Int32, maxBytes: Int) -> Data? {
        guard sqlite3_column_type(stmt, column) == SQLITE_BLOB else { return nil }
        let byteCount = sqlite3_column_bytes(stmt, column)
        guard byteCount > 0, Int(byteCount) <= maxBytes, let pointer = sqlite3_column_blob(stmt, column) else { return nil }
        return Data(bytes: pointer, count: Int(byteCount))
    }
}
