import Foundation
import SQLite3
import XCTest
@testable import Mochi

final class GeminiCostScannerTests: XCTestCase {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct ProtoEncoder {
        var data = Data()

        mutating func writeVarint(_ value: UInt64) {
            var v = value
            while v >= 0x80 {
                data.append(UInt8((v & 0x7f) | 0x80))
                v >>= 7
            }
            data.append(UInt8(v))
        }

        mutating func writeTag(field: Int, wireType: UInt64) {
            writeVarint((UInt64(field) << 3) | wireType)
        }

        mutating func writeVarintField(_ field: Int, _ value: UInt64) {
            writeTag(field: field, wireType: 0)
            writeVarint(value)
        }

        mutating func writeFixedField(_ field: Int, _ value: UInt64, byteCount: Int) {
            writeTag(field: field, wireType: byteCount == 8 ? 1 : 5)
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0.prefix(byteCount)) }
        }

        mutating func writeBytesField(_ field: Int, _ payload: Data) {
            writeTag(field: field, wireType: 2)
            writeVarint(UInt64(payload.count))
            data.append(payload)
        }

        mutating func writeStringField(_ field: Int, _ string: String) {
            writeBytesField(field, Data(string.utf8))
        }

        mutating func writeMessageField(_ field: Int, _ build: (inout ProtoEncoder) -> Void) {
            var nested = ProtoEncoder()
            build(&nested)
            writeBytesField(field, nested.data)
        }

        mutating func writePackedVarints(_ field: Int, _ values: [UInt64]) {
            var payload = ProtoEncoder()
            for v in values {
                payload.writeVarint(v)
            }
            writeBytesField(field, payload.data)
        }
    }

    private func makeGenMetadata(
        includeUsage: Bool = true,
        input: UInt64 = 0,
        cacheRead: UInt64? = nil,
        output: UInt64 = 0,
        thinking: UInt64? = nil,
        response: UInt64? = nil,
        model: String? = "gemini-4-helium",
        stepIndices: [UInt64] = [],
        packedSteps: Bool = true
    ) -> Data {
        var top = ProtoEncoder()
        top.writeMessageField(1) { inner in
            if includeUsage {
                inner.writeMessageField(4) { usage in
                    usage.writeVarintField(2, input)
                    usage.writeVarintField(3, output)
                    if let cacheRead {
                        usage.writeVarintField(5, cacheRead)
                    }
                    if let thinking {
                        usage.writeVarintField(9, thinking)
                    }
                    if let response {
                        usage.writeVarintField(10, response)
                    }
                }
            }
            if let model {
                inner.writeStringField(19, model)
            }
        }
        if !stepIndices.isEmpty {
            if packedSteps {
                top.writePackedVarints(2, stepIndices)
            } else {
                for idx in stepIndices {
                    top.writeVarintField(2, idx)
                }
            }
        }
        return top.data
    }

    private func makeStepMetadata(timestamp: UInt64) -> Data {
        var top = ProtoEncoder()
        top.writeMessageField(1) { inner in
            inner.writeVarintField(1, timestamp)
        }
        return top.data
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mochi-gemini-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func openWritableDB(at url: URL, autoCheckpoint: Bool = true) throws -> OpaquePointer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let handle = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw NSError(domain: "GeminiCostScannerTests", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        try exec(handle, "PRAGMA journal_mode=WAL;")
        if !autoCheckpoint {
            sqlite3_wal_autocheckpoint(handle, 0)
        }
        try exec(handle, """
            CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
            CREATE TABLE IF NOT EXISTS steps (idx INTEGER PRIMARY KEY, metadata BLOB);
            """)
        return handle
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "sqlite error \(rc)"
            sqlite3_free(errMsg)
            throw NSError(domain: "GeminiCostScannerTests", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private func insertStep(_ db: OpaquePointer, idx: Int64, timestamp: UInt64) throws {
        let blob = makeStepMetadata(timestamp: timestamp)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO steps(idx, metadata) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            throw NSError(domain: "GeminiCostScannerTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "prepare step failed"])
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, idx)
        _ = blob.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(raw.count), Self.sqliteTransient)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "GeminiCostScannerTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "insert step failed"])
        }
    }

    private func insertGenMetadata(_ db: OpaquePointer, idx: Int64, data: Data) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO gen_metadata(idx, data, size) VALUES (?, ?, ?)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            throw NSError(domain: "GeminiCostScannerTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "prepare gen_metadata failed"])
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, idx)
        _ = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(raw.count), Self.sqliteTransient)
        }
        sqlite3_bind_int64(stmt, 3, Int64(data.count))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "GeminiCostScannerTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "insert gen_metadata failed"])
        }
    }

    /// Every reply read, `[]` without valid usage, or nil when unreadable.
    private func records(in url: URL, now: Date, since: Date = .distantPast) -> [GeminiUsageRecord]? {
        var result: [GeminiUsageRecord] = []
        switch GeminiConversationReader.read(url, now: now, since: since, onRecord: { result.append($0) }) {
        case .unreadable: return nil
        case .noUsage: return []
        case .complete: return result
        }
    }

    private func emptyCache() -> CostUsageCache {
        CostUsageCache(version: CostUsageCache.currentVersion, files: [:], buckets: [:])
    }

    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    private func heliumPricing() -> any ClaudePricingProviding {
        PricingCatalog(config: .gemini, fallbackBundle: .main)
    }

    private func scanner(roots: [URL], pricing: (any ClaudePricingProviding)? = nil, calendar: Calendar? = nil) -> GeminiCostScanner {
        GeminiCostScanner(
            roots: { roots },
            pricing: pricing ?? heliumPricing(),
            windowDays: 30,
            calendar: calendar ?? utcCalendar()
        )
    }

    private func referenceNow() -> Date {
        ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z")!
    }

    private func unix(_ iso: String) -> UInt64 {
        UInt64(ISO8601DateFormatter().date(from: iso)!.timeIntervalSince1970)
    }

    func testCountsUncachedCachedAndOutputTokens() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-1.db")
        let db = try openWritableDB(at: dbURL)
        let ts1 = unix("2026-12-26T10:00:00Z")
        let ts2 = unix("2026-12-26T10:00:10Z")
        try insertStep(db, idx: 1, timestamp: ts2)
        try insertStep(db, idx: 2, timestamp: ts1)
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 1000, cacheRead: 4000, output: 300, thinking: 100, response: 200,
            model: "gemini-4-helium", stepIndices: [1, 2]))
        sqlite3_close(db)

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        let totals = out.buckets["2026-12-26"]?["gemini-helium"]
        XCTAssertNotNil(totals)
        XCTAssertEqual(totals?.input, 1000)
        XCTAssertEqual(totals?.cacheRead, 4000)
        XCTAssertEqual(totals?.cacheCreation, 0)
        XCTAssertEqual(totals?.output, 300)
        XCTAssertEqual(totals?.requestCount, 1)
        XCTAssertEqual(totals?.pricedCount, 1)
        // 0.0015 + 0.0003 + 0.00225 = $0.00405
        XCTAssertEqual(totals?.costNanos, 4_050_000)
    }

    func testPutsEachReplyOnItsOwnDay() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-midnight.db")
        let db = try openWritableDB(at: dbURL)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")! // UTC-5 on Dec 26

        // 2026-12-26T04:59:59Z is 2026-12-25 23:59:59 EST
        // 2026-12-26T05:00:01Z is 2026-12-26 00:00:01 EST
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T04:59:59Z"))
        try insertStep(db, idx: 2, timestamp: unix("2026-12-26T05:00:01Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 100, output: 50, thinking: 20, response: 30, model: "gemini-4-helium", stepIndices: [1]))
        try insertGenMetadata(db, idx: 1, data: makeGenMetadata(
            input: 200, output: 60, thinking: 10, response: 50, model: "gemini-4-helium", stepIndices: [2]))
        sqlite3_close(db)

        let out = scanner(roots: [dir], calendar: cal).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(out.buckets["2026-12-25"]?["gemini-helium"]?.input, 100)
        XCTAssertEqual(out.buckets["2026-12-25"]?["gemini-helium"]?.requestCount, 1)
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.input, 200)
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.requestCount, 1)
    }

    func testSkipsRecordsWhoseOutputDoesNotAddUp() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-mismatch.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 500, output: 300, thinking: 100, response: 150,
            model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(db)

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertTrue(out.buckets.isEmpty)
    }

    func testSkipsRecordsWithoutUsageModelOrTimestamp() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-missing.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        // Missing usage
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            includeUsage: false, model: "gemini-4-helium", stepIndices: [1]))
        // Missing model
        try insertGenMetadata(db, idx: 1, data: makeGenMetadata(
            input: 100, output: 50, thinking: 20, response: 30, model: nil, stepIndices: [1]))
        // Missing step reference
        try insertGenMetadata(db, idx: 2, data: makeGenMetadata(
            input: 100, output: 50, thinking: 20, response: 30, model: "gemini-4-helium", stepIndices: []))
        // Step reference that doesn't exist
        try insertGenMetadata(db, idx: 3, data: makeGenMetadata(
            input: 100, output: 50, thinking: 20, response: 30, model: "gemini-4-helium", stepIndices: [999]))
        sqlite3_close(db)

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertTrue(out.buckets.isEmpty)
    }

    func testUpdatedReplyReplacesItsOldCount() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-update.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 100, output: 20, thinking: 5, response: 15, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(db)

        let s = scanner(roots: [dir])
        let first = s.scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(first.buckets["2026-12-26"]?["gemini-helium"]?.input, 100)

        let db2 = try openWritableDB(at: dbURL)
        try insertGenMetadata(db2, idx: 0, data: makeGenMetadata(
            input: 250, output: 40, thinking: 10, response: 30, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(db2)

        let second = s.scan(cache: first, now: referenceNow())
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.input, 250)
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.output, 40)
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.requestCount, 1)
    }

    func testNoticesRepliesThatAreOnlyInTheWriteAheadLog() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-wal.db")
        let db = try openWritableDB(at: dbURL, autoCheckpoint: false)
        defer { sqlite3_close(db) }

        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 100, output: 20, thinking: 0, response: 20, model: "gemini-4-helium", stepIndices: [1]))

        let s = scanner(roots: [dir])
        let first = s.scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(first.buckets["2026-12-26"]?["gemini-helium"]?.input, 100)

        let dbAttrsBefore = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let dbSizeBefore = dbAttrsBefore[.size] as? Int64
        let dbMtimeBefore = dbAttrsBefore[.modificationDate] as? Date

        try insertStep(db, idx: 2, timestamp: unix("2026-12-26T10:05:00Z"))
        try insertGenMetadata(db, idx: 1, data: makeGenMetadata(
            input: 300, output: 60, thinking: 20, response: 40, model: "gemini-4-helium", stepIndices: [2]))

        let dbAttrsAfter = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        XCTAssertEqual(dbAttrsAfter[.size] as? Int64, dbSizeBefore)
        XCTAssertEqual(dbAttrsAfter[.modificationDate] as? Date, dbMtimeBefore)

        let second = s.scan(cache: first, now: referenceNow())
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.input, 400)
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.requestCount, 2)
    }

    func testReadingLeavesNoFilesBehind() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-clean.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 100, output: 20, thinking: 0, response: 20, model: "gemini-4-helium", stepIndices: [1]))
        try exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
        sqlite3_close(db)
        // Apple's libsqlite3 may keep empty -wal/-shm files on close; remove them to simulate a closed WAL db.
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        let before = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(before, ["conv-clean.db"])

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.input, 100)

        let after = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(after, before)
    }

    func testUnreadableFileKeepsLastTotals() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-corrupt.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 500, output: 100, thinking: 40, response: 60, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(db)

        let s = scanner(roots: [dir])
        let first = s.scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(first.buckets["2026-12-26"]?["gemini-helium"]?.input, 500)

        try Data("not a sqlite database at all!".utf8).write(to: dbURL)
        let second = s.scan(cache: first, now: referenceNow())
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.input, 500)
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.requestCount, 1)
    }

    func testDeletedConversationKeepsItsCost() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-deleted.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 700, output: 100, thinking: 0, response: 100, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(db)

        let s = scanner(roots: [dir])
        let first = s.scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(first.buckets["2026-12-26"]?["gemini-helium"]?.input, 700)

        try FileManager.default.removeItem(at: dbURL)
        let second = s.scan(cache: first, now: referenceNow())
        XCTAssertEqual(second.buckets["2026-12-26"]?["gemini-helium"]?.input, 700)

        // Once the day falls out of the 30-day window, the deleted file's state is dropped.
        let laterNow = ISO8601DateFormatter().date(from: "2027-02-15T12:00:00Z")!
        let third = s.scan(cache: second, now: laterNow)
        XCTAssertTrue(third.buckets.isEmpty)
        XCTAssertNil(third.files["conv-deleted.db"])
    }

    func testSameConversationInTwoRootsCountsOnce() throws {
        let dir = try makeTempDir()
        let rootA = dir.appendingPathComponent("rootA", isDirectory: true)
        let rootB = dir.appendingPathComponent("rootB", isDirectory: true)

        let urlA = rootA.appendingPathComponent("same-id.db")
        let dbA = try openWritableDB(at: urlA)
        try insertStep(dbA, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(dbA, idx: 0, data: makeGenMetadata(
            input: 100, output: 20, thinking: 0, response: 20, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(dbA)

        let urlB = rootB.appendingPathComponent("same-id.db")
        let dbB = try openWritableDB(at: urlB)
        try insertStep(dbB, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(dbB, idx: 0, data: makeGenMetadata(
            input: 900, output: 90, thinking: 0, response: 90, model: "gemini-4-helium", stepIndices: [1]))
        sqlite3_close(dbB)

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_798_000_000)], ofItemAtPath: urlA.path)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_798_000_500)], ofItemAtPath: urlB.path)

        let out = scanner(roots: [rootA, rootB]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.input, 900)
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.requestCount, 1)
    }

    func testRootsSkipTheBackupFolder() throws {
        let home = try makeTempDir()
        let fm = FileManager.default
        let expected = [
            home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true),
            home.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true),
            home.appendingPathComponent(".gemini/antigravity-ide/conversations", isDirectory: true),
            home.appendingPathComponent(".t3/userdata/providers/antigravity/profile-a/antigravity-acp/conversations", isDirectory: true),
        ]
        let backup = home.appendingPathComponent(".gemini/antigravity-backup/conversations", isDirectory: true)
        for url in expected + [backup] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let found = Set(GeminiConversationFiles.roots(home: home).map(\.standardizedFileURL.path))
        let expectedPaths = Set(expected.map(\.standardizedFileURL.path))
        XCTAssertEqual(found, expectedPaths)
        XCTAssertFalse(found.contains(backup.standardizedFileURL.path))
    }

    func testMalformedProtobufIsRejected() {
        // Truncated length-delimited field: tag 1 (bytes), length 5, only 2 bytes present
        XCTAssertNil(ProtobufFields(Data([0x0a, 0x05, 0x01, 0x02])))
        // 11-byte varint (10 continuation bytes + final byte)
        var elevenByteVarint = Data([0x08]) // field 1, wire type 0
        elevenByteVarint.append(contentsOf: Array(repeating: 0x80, count: 10))
        elevenByteVarint.append(0x01)
        XCTAssertNil(ProtobufFields(elevenByteVarint))
        // Length UInt64.max
        var maxLen = Data([0x0a]) // field 1, wire type 2
        maxLen.append(contentsOf: Array(repeating: 0xff, count: 9))
        maxLen.append(0x01)
        XCTAssertNil(ProtobufFields(maxLen))
        // Field number 0 (tag 0x00)
        XCTAssertNil(ProtobufFields(Data([0x00, 0x01])))
        // Truncated varint
        XCTAssertNil(ProtobufFields(Data([0x08, 0x80])))
    }

    func testTimestampOutOfRangeAndHugeTokenCountsAreSkipped() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-bounds.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2023-12-31T23:59:59Z"))
        try insertStep(db, idx: 2, timestamp: unix("2026-12-27T12:00:01Z"))
        try insertStep(db, idx: 3, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 100, output: 10, thinking: 0, response: 10, model: "gemini-4-helium", stepIndices: [1]))
        try insertGenMetadata(db, idx: 1, data: makeGenMetadata(
            input: 100, output: 10, thinking: 0, response: 10, model: "gemini-4-helium", stepIndices: [2]))
        try insertGenMetadata(db, idx: 2, data: makeGenMetadata(
            input: 100_000_001, output: 10, thinking: 0, response: 10, model: "gemini-4-helium", stepIndices: [3]))
        try insertGenMetadata(db, idx: 3, data: makeGenMetadata(
            input: UInt64(bitPattern: -5), output: 10, thinking: 0, response: 10, model: "gemini-4-helium", stepIndices: [3]))
        sqlite3_close(db)

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertTrue(out.buckets.isEmpty)
    }

    func testUnpackedStepIndicesAreAccepted() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-unpacked.db")
        let db = try openWritableDB(at: dbURL)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 120, output: 30, thinking: 10, response: 20,
            model: "gemini-4-helium", stepIndices: [1], packedSteps: false))
        sqlite3_close(db)

        let out = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        XCTAssertEqual(out.buckets["2026-12-26"]?["gemini-helium"]?.input, 120)
    }

    func testMissingTablesHoldNoRecords() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-schema.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        try exec(try XCTUnwrap(db), "CREATE TABLE unrelated (id INTEGER PRIMARY KEY);")
        sqlite3_close(db)

        XCTAssertEqual(records(in: dbURL, now: referenceNow()), [])
    }

    func testRenamedTablesDropOldTotalsInsteadOfFreezingThem() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("conv-renamed.db")
        let db = try openWritableDB(at: dbURL)
        defer { sqlite3_close(db) }
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
            input: 500, output: 100, thinking: 40, response: 60, stepIndices: [1]))
        let s = scanner(roots: [dir])
        let first = s.scan(cache: emptyCache(), now: referenceNow())
        XCTAssertFalse(first.buckets.isEmpty)

        try exec(db, "ALTER TABLE gen_metadata RENAME TO gen_metadata_v2;")
        XCTAssertTrue(s.scan(cache: first, now: referenceNow()).buckets.isEmpty)
    }

    /// Output, thinking and response moved to other fields: input alone must not pass as a cheap reply.
    func testConversationWithoutAnyOutputIsNotCounted() throws {
        let dir = try makeTempDir()
        let db = try openWritableDB(at: dir.appendingPathComponent("conv-moved.db"))
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        for idx in 0..<3 as Range<Int64> {
            try insertGenMetadata(db, idx: idx, data: makeGenMetadata(input: 5000, output: 0, stepIndices: [1]))
        }
        sqlite3_close(db)
        XCTAssertTrue(scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow()).buckets.isEmpty)
    }

    /// Antigravity can change its format partway through a conversation, so earlier complete replies
    /// must not vouch for later ones whose output can no longer be found.
    func testReplyWithoutInputOrOutputIsNotCountedBesideCompleteOnes() throws {
        let dir = try makeTempDir()
        let db = try openWritableDB(at: dir.appendingPathComponent("conv-mixed.db"))
        try insertStep(db, idx: 1, timestamp: unix("2026-10-01T10:00:00Z"))
        try insertStep(db, idx: 2, timestamp: unix("2026-12-25T10:00:00Z"))
        try insertStep(db, idx: 3, timestamp: unix("2026-12-26T10:00:00Z"))
        for step in [1, 2] as [Int64] {
            try insertGenMetadata(db, idx: step, data: makeGenMetadata(
                input: 100, output: 20, thinking: 5, response: 15, stepIndices: [UInt64(step)]))
        }
        try insertGenMetadata(db, idx: 3, data: makeGenMetadata(input: 5000, output: 0, stepIndices: [3]))
        try insertGenMetadata(db, idx: 4, data: makeGenMetadata(input: 0, output: 20, thinking: 5, response: 15, stepIndices: [3]))
        sqlite3_close(db)
        let buckets = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow()).buckets
        XCTAssertEqual(buckets["2026-12-25"]?["gemini-helium"]?.input, 100)
        XCTAssertNil(buckets["2026-12-26"])
    }

    func testTokenFieldOfAnotherTypeIsRejected() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-type.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        var top = ProtoEncoder()
        top.writeMessageField(1) { inner in
            inner.writeMessageField(4) { usage in
                usage.writeStringField(2, "1000")
                usage.writeVarintField(3, 20)
                usage.writeVarintField(10, 20)
            }
            inner.writeStringField(19, "gemini-4-helium")
        }
        top.writePackedVarints(2, [1])
        try insertGenMetadata(db, idx: 0, data: top.data)
        sqlite3_close(db)
        XCTAssertEqual(records(in: url, now: referenceNow()), [])
    }

    func testOversizedDataIsRejected() throws {
        var manyFields = Data()
        for _ in 0...ProtobufFields.maxValueCount { manyFields.append(contentsOf: [0x08, 0x01]) }
        XCTAssertNil(ProtobufFields(manyFields))

        var packed = ProtoEncoder()
        packed.writeBytesField(2, Data(repeating: 1, count: ProtobufFields.maxValueCount + 1))
        XCTAssertEqual(ProtobufFields(packed.data)?.varints(2), [])

        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-big.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        var big = makeGenMetadata(input: 100, output: 20, thinking: 5, response: 15, stepIndices: [1])
        var padding = ProtoEncoder()
        padding.writeBytesField(7, Data(count: GeminiConversationReader.maxReplyBytes))
        big.append(padding.data)
        try insertGenMetadata(db, idx: 0, data: big)
        sqlite3_close(db)
        XCTAssertEqual(records(in: url, now: referenceNow()), [])
    }

    func testRepliesBeforeTheWindowAreNotCollected() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-old.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-10-01T10:00:00Z"))
        try insertStep(db, idx: 2, timestamp: unix("2026-12-26T10:00:00Z"))
        for (idx, step) in [(0, 1), (1, 2)] as [(Int64, UInt64)] {
            try insertGenMetadata(db, idx: idx, data: makeGenMetadata(input: 100, output: 20, thinking: 5, response: 15, stepIndices: [step]))
        }
        sqlite3_close(db)
        let since = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!
        XCTAssertEqual(records(in: url, now: referenceNow(), since: since)?.count, 1)
    }

    /// Without its index file, a leftover log can't be read safely, and ignoring it would miss replies.
    func testLeftoverWriteAheadLogIsNotIgnored() throws {
        let dir = try makeTempDir()
        let live = dir.appendingPathComponent("live.db")
        let db = try openWritableDB(at: live, autoCheckpoint: false)
        defer { sqlite3_close(db) }
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        let copy = dir.appendingPathComponent("copy.db")
        try FileManager.default.copyItem(atPath: live.path, toPath: copy.path)
        try FileManager.default.copyItem(atPath: live.path + "-wal", toPath: copy.path + "-wal")

        XCTAssertNil(records(in: copy, now: referenceNow()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path + "-shm"))
    }

    func testAbsurdPricesLeaveRepliesUnpriced() throws {
        struct Prices: ClaudePricingProviding {
            let perToken: Double
            func pricing(model: String) -> ClaudeModelPricing? {
                ClaudeModelPricing(
                    inputPerToken: perToken, outputPerToken: perToken, cacheCreationPerToken: 0, cacheReadPerToken: 0,
                    cacheCreation1hPerToken: nil, thresholdTokens: nil, inputPerTokenAboveThreshold: nil,
                    outputPerTokenAboveThreshold: nil, cacheCreationPerTokenAboveThreshold: nil, cacheReadPerTokenAboveThreshold: nil)
            }
        }
        let dir = try makeTempDir()
        let db = try openWritableDB(at: dir.appendingPathComponent("conv-price.db"))
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(input: 100, output: 20, thinking: 5, response: 15, stepIndices: [1]))
        sqlite3_close(db)
        for price in [1e300, .infinity, .nan, -1] {
            let totals = scanner(roots: [dir], pricing: Prices(perToken: price))
                .scan(cache: emptyCache(), now: referenceNow()).buckets["2026-12-26"]?["gemini-helium"]
            XCTAssertEqual(totals?.requestCount, 1)
            XCTAssertEqual(totals?.pricedCount, 0)
            XCTAssertEqual(totals?.costNanos, 0)
        }
    }

    /// A cached count stored as a fixed-width number must not pass as "no cached tokens",
    /// even next to replies in the known format.
    func testFixedWidthTokenCountsAreRejected() throws {
        for byteCount in [4, 8] {
            for alsoVarint in [false, true] {
                let dir = try makeTempDir()
                let db = try openWritableDB(at: dir.appendingPathComponent("conv-fixed.db"))
                try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
                var top = ProtoEncoder()
                top.writeMessageField(1) { inner in
                    inner.writeMessageField(4) { usage in
                        usage.writeVarintField(2, 1000)
                        usage.writeVarintField(3, 20)
                        if alsoVarint { usage.writeVarintField(5, 1) }
                        usage.writeFixedField(5, 90_000, byteCount: byteCount)
                        usage.writeVarintField(10, 20)
                    }
                    inner.writeStringField(19, "gemini-4-helium")
                }
                top.writePackedVarints(2, [1])
                try insertGenMetadata(db, idx: 0, data: top.data)
                try insertGenMetadata(db, idx: 1, data: makeGenMetadata(
                    input: 100, output: 20, thinking: 5, response: 15, stepIndices: [1]))
                sqlite3_close(db)
                let totals = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
                    .buckets["2026-12-26"]?["gemini-helium"]
                XCTAssertEqual(totals?.requestCount, 1)
                XCTAssertEqual(totals?.input, 100)
            }
        }
    }

    func testNewPricesKeepSpendThatCannotBeReadAgain() throws {
        let dir = try makeTempDir()
        for name in ["deleted", "damaged", "readable"] {
            let db = try openWritableDB(at: dir.appendingPathComponent("\(name).db"))
            try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
            try insertGenMetadata(db, idx: 0, data: makeGenMetadata(
                input: 1000, output: 20, thinking: 5, response: 15, stepIndices: [1]))
            sqlite3_close(db)
        }
        struct NewPrices: ClaudePricingProviding {
            func pricing(model: String) -> ClaudeModelPricing? {
                ClaudeModelPricing(
                    inputPerToken: 1, outputPerToken: 0, cacheCreationPerToken: 0, cacheReadPerToken: 0,
                    cacheCreation1hPerToken: nil, thresholdTokens: nil, inputPerTokenAboveThreshold: nil,
                    outputPerTokenAboveThreshold: nil, cacheCreationPerTokenAboveThreshold: nil, cacheReadPerTokenAboveThreshold: nil)
            }
        }
        let first = scanner(roots: [dir]).scan(cache: emptyCache(), now: referenceNow())
        let oldCost = try XCTUnwrap(first.files["deleted.db"]?.buckets?["2026-12-26"]?["gemini-helium"]?.costNanos)

        try FileManager.default.removeItem(at: dir.appendingPathComponent("deleted.db"))
        try Data("not a database".utf8).write(to: dir.appendingPathComponent("damaged.db"))
        let reset = first.reconciled(withPricingSignature: "new", timeZoneIdentifier: "UTC")
        let second = scanner(roots: [dir], pricing: NewPrices()).scan(cache: reset, now: referenceNow())

        let totals = second.buckets["2026-12-26"]?["gemini-helium"]
        XCTAssertEqual(totals?.requestCount, 3)
        XCTAssertEqual(totals?.costNanos, 2 * oldCost + 1000 * 1_000_000_000)
    }

    func testTotalsStopAtTheLargestNumberInsteadOfOverflowing() {
        let huge = ModelTokenTotals(input: .max, cacheRead: .max, output: .max, costNanos: .max, requestCount: .max, pricedCount: .max)
        let sum = huge + huge
        XCTAssertEqual(sum.costNanos, .max)
        XCTAssertEqual(sum.totalTokens, .max)
        let day = DailyCostReport.dayKey(referenceNow(), calendar: utcCalendar())
        let earlier = "2026-12-25"
        let report = DailyCostReport.make(
            provider: .gemini, buckets: [day: ["m": huge], earlier: ["m": huge]],
            windowStart: referenceNow().addingTimeInterval(-86_400), today: referenceNow(), calendar: utcCalendar())
        XCTAssertEqual(report.windowTokens, .max)
    }

    /// The reader caps how long a value SQLite may load, so this is `[]` rather than nil
    /// only when an oversized value is skipped before it reaches memory.
    func testOversizedValuesAreNeverLoaded() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-huge.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(input: 100, output: 20, thinking: 5, response: 15, stepIndices: [1]))
        let size = GeminiConversationReader.maxReplyBytes + 1
        try exec(db, "INSERT INTO gen_metadata(idx, data) VALUES (1, zeroblob(\(size)));")
        try exec(db, "INSERT INTO steps(idx, metadata) VALUES (2, zeroblob(\(size)));")
        try exec(db, "INSERT INTO gen_metadata(idx, data) VALUES (2, CAST(zeroblob(\(size)) AS TEXT));")
        sqlite3_close(db)
        XCTAssertEqual(records(in: url, now: referenceNow())?.count, 1)
    }

    func testConversationWithTooManyModelsIsNotCounted() throws {
        for (count, isCounted) in [(GeminiConversationReader.maxModelCount, true), (GeminiConversationReader.maxModelCount + 1, false)] {
            let dir = try makeTempDir()
            let url = dir.appendingPathComponent("conv-models.db")
            let db = try openWritableDB(at: url)
            try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
            try exec(db, "BEGIN;")
            for idx in 0..<count {
                try insertGenMetadata(db, idx: Int64(idx), data: makeGenMetadata(
                    input: 100, output: 20, thinking: 5, response: 15, model: "model-\(idx)", stepIndices: [1]))
            }
            try exec(db, "COMMIT;")
            sqlite3_close(db)
            XCTAssertEqual(records(in: url, now: referenceNow())?.count, isCounted ? count : 0)
        }
    }

    /// The writer is another process, like Antigravity: SQLite shares one index between connections in the
    /// same process, which would hide what Mochi's own access does. CI also runs this on macOS 15.
    func testReadingALiveConversationChangesNoFiles() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-live.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try insertGenMetadata(db, idx: 0, data: makeGenMetadata(input: 100, output: 20, thinking: 5, response: 15, stepIndices: [1]))
        sqlite3_close(db)

        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        writer.arguments = ["-batch", "-init", "/dev/null", url.path]
        let input = Pipe(), output = Pipe()
        writer.standardInput = input
        writer.standardOutput = output
        writer.standardError = FileHandle.nullDevice
        try writer.run()
        defer {
            try? input.fileHandleForWriting.close()
            writer.waitUntilExit()
        }
        // The second reply stays in the write-ahead log while the writer is open.
        try input.fileHandleForWriting.write(contentsOf: Data("""
            PRAGMA wal_autocheckpoint=0;
            INSERT INTO gen_metadata(idx, data) SELECT 1, data FROM gen_metadata;
            SELECT 'ready';

            """.utf8))
        var printed = ""
        while !printed.contains("ready") {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { return XCTFail("The writer quit early") }
            printed += String(decoding: chunk, as: UTF8.self)
        }

        func contents() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: dir.path).map {
                ($0, try Data(contentsOf: dir.appendingPathComponent($0)))
            })
        }
        let before = try contents()
        XCTAssertEqual(Set(before.keys), ["conv-live.db", "conv-live.db-wal", "conv-live.db-shm"])
        XCTAssertEqual(records(in: url, now: referenceNow())?.count, 2)
        let after = try contents()
        for (name, data) in before { XCTAssertTrue(after[name] == data, "\(name) changed") }
        XCTAssertEqual(after.count, before.count)
    }

    /// Antigravity can quit between Mochi's check for its index file and Mochi opening the database.
    func testIndexFileThatDisappearsIsNotRecreated() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("conv-quit.db")
        let db = try openWritableDB(at: url)
        try insertStep(db, idx: 1, timestamp: unix("2026-12-26T10:00:00Z"))
        try exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
        sqlite3_close(db)
        try? FileManager.default.removeItem(atPath: url.path + "-wal")
        try? FileManager.default.removeItem(atPath: url.path + "-shm")

        var reader: OpaquePointer?
        let uri = GeminiConversationReader.databaseURI(for: url, isInUse: true)
        if sqlite3_open_v2(uri, &reader, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
            _ = sqlite3_exec(reader, "SELECT count(*) FROM steps;", nil, nil, nil)
        }
        sqlite3_close(reader)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["conv-quit.db"])
    }
}
