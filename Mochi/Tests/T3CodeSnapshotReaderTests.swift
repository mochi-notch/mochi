import SQLite3
import XCTest
@testable import Mochi

/// Compares reads that reuse earlier work with reads that start from nothing.
@MainActor
final class T3CodeSnapshotReaderTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("statev2.sqlite") }

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-t3-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: Reusing parsed items

    func testReadsMatchAFreshReadOverRandomChanges() throws {
        var random = SeededRandom(state: 0x6d6f_6368_69)
        var database = try Database(url)
        for thread in 0..<4 { try database.addThread("t\(thread)") }
        // As if every change were long past, so unchanged files are always trusted.
        let reader = T3CodeSnapshotReader(now: { Date().addingTimeInterval(10) })
        let cached = EventLog(), fresh = EventLog()
        var runs = Dictionary(uniqueKeysWithValues: (0..<4).map { ("t\($0)", "run-t\($0)") })

        for step in 0..<1200 {
            let thread = "t\(Int.random(in: 0..<4, using: &random))"
            let item = "\(thread)-i\(Int.random(in: 0..<8, using: &random))"
            switch Int.random(in: 0..<16, using: &random) {
            case 0...3:
                try database.putTool(
                    item, thread: thread, run: try XCTUnwrap(runs[thread]), ordinal: Int.random(in: 0..<5, using: &random),
                    type: ["command_execution", "file_change", "reasoning"].randomElement(using: &random)!,
                    status: ["running", "completed", "failed"].randomElement(using: &random)!,
                    updatedAt: "u\(step)", payload: #"{"input":"c\#(step)","fileName":"f\#(step)"}"#
                )
            case 4:
                try database.run("UPDATE turn_items SET payload_json = '{\"input\":\"edited \(step)\"}', updated_at = 'u\(step)' WHERE turn_item_id = '\(item)'")
            case 5:
                // Longer or shorter without a new date.
                try database.run("UPDATE turn_items SET payload_json = '{\"input\":\"\(String(repeating: "x", count: step))\"}' WHERE turn_item_id = '\(item)'")
            case 6:
                try database.run("UPDATE turn_items SET payload_json = 'not JSON \(step)', updated_at = 'u\(step)' WHERE turn_item_id = '\(item)'")
            case 7:
                try database.run("DELETE FROM turn_items WHERE turn_item_id = '\(item)'")
            case 8:
                let request = "q\(Int.random(in: 0..<4, using: &random))"
                try database.run("""
                INSERT OR REPLACE INTO runtime_requests VALUES ('\(request)', '\(thread)',
                    '\(["command", "file-change"].randomElement(using: &random)!)',
                    '\(["pending", "resolved"].randomElement(using: &random)!)', 'c\(Int.random(in: 0..<3, using: &random))')
                """)
            case 9:
                try database.run("UPDATE runs SET status = '\(["running", "completed"].randomElement(using: &random)!)' WHERE thread_id = '\(thread)'")
            case 10:
                try database.run("""
                INSERT OR REPLACE INTO messages VALUES ('m\(Int.random(in: 0..<12, using: &random))', '\(thread)',
                    \(["'\(runs[thread] ?? "")'", "'old'", "NULL"].randomElement(using: &random)!),
                    '\(["user", "assistant"].randomElement(using: &random)!)', 0, '{"text":"message \(step)"}')
                """)
            case 11 where step.isMultiple(of: 4):
                let run = "run-\(thread)-\(step)"
                runs[thread] = run
                try database.run("INSERT INTO runs VALUES ('\(run)', '\(thread)', \(step + 2), 'claudeAgent', NULL, 'running', '\(Database.date(step))', NULL, '{}')")
                try database.putTool("\(run)-i", thread: thread, run: run, ordinal: 1, updatedAt: "u\(step)", payload: #"{"input":"new run"}"#)
            case 12:
                // The hook session of a chat comes or goes, which changes nothing in the database.
                let hooked: Set<String> = Bool.random(using: &random) ? ["native-\(thread)"] : []
                cached.hooked = hooked
                fresh.hooked = hooked
            case 13:
                try database.run("PRAGMA wal_checkpoint(\(["TRUNCATE", "RESTART"].randomElement(using: &random)!))")
            case 14 where step.isMultiple(of: 3):
                try database.run("VACUUM")
            case 15 where step.isMultiple(of: 3):
                database.close()
                database = try Database(url, isNew: false)
            default:
                break
            }

            let expected = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
            let actual = try XCTUnwrap(reader.read(databaseURL: url))
            guard actual == expected else { return XCTFail("Different after change \(step)") }
            for snapshot in actual {
                XCTAssertEqual(snapshot.userPrompt, try database.newestPrompt(snapshot), "Prompt after change \(step)")
            }
            guard cached.show(actual) == fresh.show(expected) else { return XCTFail("Different events after change \(step)") }
        }
        XCTAssertLessThan(reader.readCountForTesting, 1200)
    }

    func testThePendingRequestIsTheOldestOne() throws {
        let database = try Database(url)
        try database.addThread("chat")
        try database.run("""
        INSERT INTO runtime_requests VALUES
            ('a', 'chat', 'file-change', 'pending', '2026-12-07T14:36:00.000Z'),
            ('c', 'chat', 'command', 'pending', '2026-12-07T14:35:00.000Z'),
            ('b', 'chat', 'mcp-elicitation', 'pending', '2026-12-07T14:35:00.000Z')
        """)
        func pending() throws -> [String?] {
            let chat = try XCTUnwrap(T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url)?.first)
            return [chat.pendingRequestId, chat.pendingRequestKind]
        }
        XCTAssertEqual(try pending(), ["b", "mcp-elicitation"])
        try database.run("UPDATE runtime_requests SET status = 'resolved' WHERE runtime_request_id = 'b'")
        XCTAssertEqual(try pending(), ["c", "command"])
        try database.run("UPDATE runtime_requests SET status = 'resolved' WHERE runtime_request_id = 'c'")
        XCTAssertEqual(try pending(), ["a", "file-change"])
        try database.run("UPDATE runtime_requests SET status = 'resolved'")
        XCTAssertEqual(try pending(), [nil, nil])
    }

    func testOlderDatabasesAreReadWithoutTheMissingParts() throws {
        let database = try Database(url)
        try database.addThread("chat")
        try database.putTool("tool", thread: "chat", run: "run-chat", ordinal: 1, updatedAt: "u", payload: #"{"input":"ls"}"#)
        try database.run("INSERT INTO runtime_requests VALUES ('z', 'chat', 'command', 'pending', 'c'), ('a', 'chat', 'file', 'pending', 'c')")
        let reader = T3CodeSnapshotReader(now: { Date().addingTimeInterval(10) })
        func check(_ step: String, tools: Int = 1, request: String = "a") throws {
            let chat = try XCTUnwrap(reader.read(databaseURL: url)?.first, step)
            XCTAssertEqual(chat.toolItems.count, tools, step)
            XCTAssertEqual(chat.pendingRequestId, request, step)
            XCTAssertEqual([chat], T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url), step)
        }
        try check("complete")
        try database.run("DROP INDEX turn_items_run_idx")
        try check("no index")
        try database.run("ALTER TABLE turn_items ADD COLUMN extra TEXT")
        try check("a new column")
        try database.run("ALTER TABLE turn_items DROP COLUMN updated_at")
        try check("no item dates")
        try database.run("ALTER TABLE runtime_requests DROP COLUMN created_at")
        try check("no request dates", request: "z")
        try database.run("DROP TABLE subagents")
        try check("no subagents", request: "z")
        try database.run("DROP TABLE turn_items")
        try check("no items", tools: 0, request: "z")
        try database.run("DROP TABLE messages")
        try check("no messages", tools: 0, request: "z")
        // Without the thread list there is nothing to go by, which must not look like an empty list.
        try database.run("DROP TABLE runs")
        XCTAssertNil(reader.read(databaseURL: url))
    }

    // MARK: Skipping reads

    func testUnchangedFilesAreNotReadAgain() throws {
        let database = try Database(url)
        try database.addThread("chat")
        var offset: TimeInterval = 0
        let start = Date()
        // Stands still between checks, so a slow machine can't change the outcome.
        let reader = T3CodeSnapshotReader(now: { start.addingTimeInterval(offset) })
        func reads(at time: TimeInterval) -> Int {
            offset = time
            let before = reader.readCountForTesting
            XCTAssertEqual(reader.read(databaseURL: url), T3CodeSQLiteReader.readActiveSnapshots(databaseURL: url))
            return reader.readCountForTesting - before
        }

        // Files that changed less than a second ago can't be trusted yet.
        XCTAssertEqual(reads(at: 0.5), 1)
        XCTAssertEqual(reads(at: 0.5), 1)
        XCTAssertEqual(reads(at: 100), 1)
        XCTAssertEqual(reads(at: 100), 0)
        XCTAssertEqual(reads(at: 127), 0)
        XCTAssertEqual(reads(at: 130), 1)
        XCTAssertEqual(reads(at: 132), 0)
        // The clock was set back.
        XCTAssertEqual(reads(at: 110), 1)

        try database.run("INSERT INTO runtime_requests VALUES ('q', 'chat', 'command', 'pending', 'c')")
        XCTAssertEqual(reads(at: 111), 1)
        XCTAssertEqual(reader.read(databaseURL: url)?.first?.pendingRequestId, "q")
        XCTAssertEqual(reads(at: 111), 0)
        try database.run("PRAGMA wal_checkpoint(TRUNCATE)")
        XCTAssertEqual(reads(at: 112), 1)
    }

    func testReplacedAndMissingFilesAreNoticed() throws {
        var database = try Database(url)
        try database.addThread("old")
        try database.putTool("tool", thread: "old", run: "run-old", ordinal: 1, updatedAt: "u", payload: #"{"input":"old"}"#)
        let reader = T3CodeSnapshotReader(now: { Date().addingTimeInterval(10) })
        XCTAssertEqual(reader.read(databaseURL: url)?.map(\.threadId), ["old"])
        database.close()

        // Same rows and dates in another file, only the tool differs.
        let other = directory.appendingPathComponent("other.sqlite")
        database = try Database(other)
        try database.addThread("old")
        try database.putTool("tool", thread: "old", run: "run-old", ordinal: 1, updatedAt: "u", payload: #"{"input":"replaced"}"#)
        database.close()
        XCTAssertEqual(rename(other.path, url.path), 0)
        XCTAssertEqual(reader.read(databaseURL: url)?.first?.toolItems.first?.toolInput["command"], "replaced")

        try FileManager.default.removeItem(at: url)
        XCTAssertNil(reader.read(databaseURL: url))
        try Data("not a database".utf8).write(to: url)
        XCTAssertNil(reader.read(databaseURL: url))
        try FileManager.default.removeItem(at: url)
        database = try Database(url)
        try database.addThread("new")
        XCTAssertEqual(reader.read(databaseURL: url)?.map(\.threadId), ["new"])
        database.close()
    }

    func testAFailedReadIsTriedAgain() throws {
        let database = try Database(url, journal: "DELETE")
        try database.addThread("chat")
        let reader = T3CodeSnapshotReader(now: { Date().addingTimeInterval(10) })
        try database.run("BEGIN EXCLUSIVE")
        XCTAssertNil(reader.read(databaseURL: url))
        try database.run("COMMIT")
        XCTAssertEqual(reader.read(databaseURL: url)?.count, 1)
    }

    // MARK: Helpers

    private struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }

    /// The events a monitor sends for the rows it is shown.
    private final class EventLog {
        var hooked: Set<String> = []
        private var events: [String] = []
        private var sessions: Set<ProviderSessionKey> = []
        // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
        nonisolated deinit {}
        private lazy var monitor = T3CodeSessionMonitor(
            homeURL: URL(fileURLWithPath: "/var/empty"),
            hooksEnabled: { _ in true },
            activeHookSessionIDs: { [unowned self] in [.claude: hooked] },
            sleepRetirementAge: { nil },
            hasSessionInStore: { [unowned self] in sessions.contains($0) },
            now: { Database.start },
            emitEvent: { [unowned self] event in
                let command = event.toolInput?["command"]?.value as? String ?? "-"
                events.append("\(event.rawSessionId) \(event.event) \(event.toolUseId ?? "-") \(event.tool ?? "-") \(command)")
                if event.event == .sessionEnded { sessions.remove(event.sessionKey) } else { sessions.insert(event.sessionKey) }
            },
            updateSessionDetails: { _, _, _, _ in },
            updateLineage: { _, _, _ in },
            readSnapshots: { _ in nil },
            codexHomeForInstance: { _ in nil }
        )

        func show(_ snapshots: [T3CodeThreadSnapshot]) -> [String] {
            events.removeAll()
            monitor.applyPollResult(serverRunning: true, snapshots: snapshots)
            // Chats of the same age are visited in no fixed order.
            return events.sorted()
        }
    }

    /// A T3 database with the columns Mochi reads. Statements may leave out the long table prefix.
    private struct Database {
        static let start = Date(timeIntervalSince1970: 1_800_000_000)
        private static let tables = [
            "threads", "provider_sessions", "runs", "runtime_requests", "turn_items", "messages", "subagents",
        ]
        private let db: OpaquePointer

        init(_ url: URL, isNew: Bool = true, journal: String = "WAL") throws {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
            self.db = try XCTUnwrap(db)
            guard isNew else { return }
            try run("""
            PRAGMA journal_mode = \(journal);
            CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT);
            CREATE TABLE provider_session_runtime (thread_id TEXT PRIMARY KEY, resume_cursor_json TEXT);
            CREATE TABLE threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, default_provider TEXT,
                runtime_mode TEXT, interaction_mode TEXT, active_provider_thread_id TEXT, updated_at TEXT,
                archived_at TEXT, deleted_at TEXT, payload_json TEXT);
            CREATE TABLE provider_sessions (provider_session_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT,
                status TEXT, updated_at TEXT, driver TEXT);
            CREATE TABLE runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT,
                provider_thread_id TEXT, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT);
            CREATE TABLE runtime_requests (runtime_request_id TEXT PRIMARY KEY, thread_id TEXT, kind TEXT,
                status TEXT, created_at TEXT);
            CREATE TABLE turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, ordinal INTEGER,
                type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
            CREATE INDEX turn_items_run_idx ON turn_items(run_id, ordinal);
            CREATE TABLE messages (message_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, role TEXT,
                streaming INTEGER, payload_json TEXT);
            CREATE TABLE subagents (subagent_id TEXT PRIMARY KEY, child_thread_id TEXT, status TEXT,
                started_at TEXT, updated_at TEXT);
            """)
        }

        func close() { sqlite3_close_v2(db) }

        func run(_ sql: String) throws {
            var sql = sql
            for table in Self.tables {
                for word in ["TABLE", "INTO", "UPDATE", "FROM", "ON"] {
                    for end in [" ", "("] {
                        sql = sql.replacingOccurrences(
                            of: "\(word) \(table)\(end)", with: "\(word) orchestration_v2_projection_\(table)\(end)")
                    }
                }
                if sql.hasSuffix(" \(table)") { sql = sql.dropLast(table.count) + "orchestration_v2_projection_\(table)" }
            }
            let result = sqlite3_exec(db, sql, nil, nil, nil)
            XCTAssertEqual(result, SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        }

        static func date(_ seconds: Int) -> String {
            ISO8601Timestamps.fractional.string(from: start.addingTimeInterval(TimeInterval(seconds)))
        }

        func addThread(_ id: String) throws {
            try run("""
            INSERT INTO threads VALUES ('\(id)', 'p', 'Chat \(id)', 'claudeAgent', 'auto', 'default', NULL,
                '\(Self.date(0))', NULL, NULL, '{}');
            INSERT INTO provider_sessions VALUES ('ps-\(id)', '\(id)', 'claudeAgent', 'ready', '\(Self.date(0))', NULL);
            INSERT INTO runs VALUES ('run-\(id)', '\(id)', 1, 'claudeAgent', 'x:native-thread:native-\(id)', 'running',
                '\(Self.date(0))', NULL, '{"startedAt":"\(Self.date(1))"}');
            INSERT INTO messages VALUES ('u-\(id)', '\(id)', 'run-\(id)', 'user', 0, '{"text":"Prompt \(id)"}');
            """)
        }

        func putTool(
            _ id: String, thread: String, run runId: String, ordinal: Int, type: String = "command_execution",
            status: String = "running", updatedAt: String, payload: String
        ) throws {
            try run("""
            INSERT OR REPLACE INTO turn_items (turn_item_id, thread_id, run_id, ordinal, type, status, updated_at, payload_json)
            VALUES ('\(id)', '\(thread)', '\(runId)', \(ordinal), '\(type)', '\(status)', '\(updatedAt)', '\(payload)')
            """)
        }

        /// Looks at every message, newest first.
        func newestPrompt(_ snapshot: T3CodeThreadSnapshot) throws -> String? {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let query = """
            SELECT json_extract(payload_json, '$.text') FROM orchestration_v2_projection_messages
            WHERE thread_id = '\(snapshot.threadId)' AND role = 'user'
            ORDER BY run_id IS '\(snapshot.runId ?? "")' DESC, rowid DESC
            """
            XCTAssertEqual(sqlite3_prepare_v2(db, query, -1, &statement, nil), SQLITE_OK)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return sqlite3_column_text(statement, 0).map { String(cString: $0) }
        }
    }
}
