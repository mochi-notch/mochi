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
    private static let busyTimeoutMs: Int32 = 1000
    /// 2024-01-01T00:00:00Z
    private static let minUnixTimestamp: UInt64 = 1_704_067_200
    private static let maxFutureSkewSeconds: TimeInterval = 86_400
    private static let maxTokenCount: UInt64 = 100_000_000

    /// Nil when the file can't be read now (locked, damaged, incompatible schema);
    /// `[]` when the file is readable but holds no valid usage records.
    static func records(in url: URL, now: Date) -> [GeminiUsageRecord]? {
        let isInUse = FileManager.default.fileExists(atPath: url.path + "-shm")
        var db: OpaquePointer?
        let openResult: Int32
        if isInUse {
            openResult = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        } else {
            let uri = URL(fileURLWithPath: url.path).absoluteString + "?immutable=1"
            openResult = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        }
        defer {
            if let db { sqlite3_close(db) }
        }
        guard openResult == SQLITE_OK, let handle = db else { return nil }

        sqlite3_busy_timeout(handle, busyTimeoutMs)

        // Hold a single read snapshot across steps and gen_metadata so concurrent WAL writes
        // cannot make a reply reference a step that was not yet visible.
        guard sqlite3_exec(handle, "BEGIN;", nil, nil, nil) == SQLITE_OK else { return nil }
        defer { _ = sqlite3_exec(handle, "ROLLBACK;", nil, nil, nil) }

        guard let stepTimes = readStepTimestamps(from: handle) else { return nil }
        return readGenMetadata(from: handle, stepTimes: stepTimes, now: now)
    }

    private static func readStepTimestamps(from db: OpaquePointer) -> [UInt64: UInt64]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT idx, metadata FROM steps", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        var timestamps: [UInt64: UInt64] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return nil }

            let rawIdx = sqlite3_column_int64(stmt, 0)
            guard rawIdx >= 0,
                  let blob = readBlob(stmt, column: 1),
                  let outer = ProtobufFields(blob),
                  let innerData = outer.bytes(1),
                  let inner = ProtobufFields(innerData),
                  let ts = inner.varint(1) else { continue }
            timestamps[UInt64(rawIdx)] = ts
        }
        return timestamps
    }

    private static func readGenMetadata(from db: OpaquePointer,
                                        stepTimes: [UInt64: UInt64],
                                        now: Date) -> [GeminiUsageRecord]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM gen_metadata", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        let maxTimestamp = now.timeIntervalSince1970 + maxFutureSkewSeconds
        var results: [GeminiUsageRecord] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { return nil }

            guard let blob = readBlob(stmt, column: 0),
                  let record = parseRecord(blob, stepTimes: stepTimes, maxTimestamp: maxTimestamp) else { continue }
            results.append(record)
        }
        return results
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
              let model = String(data: modelData, encoding: .utf8),
              !model.isEmpty else { return nil }

        let input = usage.varint(2) ?? 0
        let output = usage.varint(3) ?? 0
        let cacheRead = usage.varint(5) ?? 0
        let thinking = usage.varint(9) ?? 0
        let response = usage.varint(10) ?? 0

        guard input <= maxTokenCount,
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

    private static func readBlob(_ stmt: OpaquePointer, column: Int32) -> Data? {
        guard sqlite3_column_type(stmt, column) == SQLITE_BLOB else { return nil }
        let byteCount = sqlite3_column_bytes(stmt, column)
        guard byteCount > 0, let pointer = sqlite3_column_blob(stmt, column) else { return nil }
        return Data(bytes: pointer, count: Int(byteCount))
    }
}
