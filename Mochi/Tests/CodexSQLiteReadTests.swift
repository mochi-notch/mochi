import Foundation
import SQLite3
import XCTest
@testable import Mochi

/// Codex keeps its databases in WAL mode and may be writing to them while Mochi reads.
final class CodexSQLiteReadTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi sqlite \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testADatabaseInUseIsReadWithoutBeingChangeable() throws {
        let database = try makeDatabase(named: "live.sqlite")
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "SELECT * FROM threads", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(FileManager.default.fileExists(atPath: database.path + "-shm"))

        XCTAssertEqual(CodexFileSystem.runSQLite(query: "SELECT title FROM threads", databasePath: database.path), "one")
        XCTAssertNil(CodexFileSystem.runSQLite(query: "INSERT INTO threads VALUES ('two')", databasePath: database.path))
        XCTAssertEqual(CodexFileSystem.runSQLite(query: "SELECT count(*) FROM threads", databasePath: database.path), "1")
    }

    func testAClosedDatabaseIsReadWithoutLeavingFilesBesideIt() throws {
        let live = try makeDatabase(named: "live.sqlite")
        let closed = folder.appendingPathComponent("closed #1.sqlite")
        try FileManager.default.copyItem(at: live, to: closed)

        XCTAssertEqual(CodexFileSystem.runSQLite(query: "SELECT title FROM threads", databasePath: closed.path), "one")
        XCTAssertNil(CodexFileSystem.runSQLite(query: "INSERT INTO threads VALUES ('two')", databasePath: closed.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("closed") }, ["closed #1.sqlite"]
        )
    }

    private func makeDatabase(named name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let setup = "PRAGMA journal_mode=WAL; CREATE TABLE threads(title); INSERT INTO threads VALUES ('one'); PRAGMA wal_checkpoint(TRUNCATE);"
        XCTAssertEqual(runProcess(executable: "/usr/bin/sqlite3", arguments: ["-init", "/dev/null", url.path, setup], timeout: 5)?.status, 0)
        return url
    }
}
