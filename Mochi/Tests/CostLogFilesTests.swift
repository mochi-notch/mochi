import XCTest
@testable import Mochi

final class CostLogFilesTests: XCTestCase {
    private func offset(of marker: String, in line: String, from start: Int = 0) -> Int? {
        Array(line.utf8).withUnsafeBytes { LogLineMarker(marker).offset(in: $0, from: start) }
    }

    func testMarkerIsFoundAtTheStartMiddleAndEndOfALine() {
        let expected = [0, 4, 8]
        XCTAssertEqual([offset(of: "usage", in: "usage..."),
                        offset(of: "usage", in: "....usage..."),
                        offset(of: "usage", in: "........usage")], expected)
    }

    func testMarkerRightAfterAPartialMatchIsFound() {
        let expectedOffset = 1
        XCTAssertEqual(offset(of: "aab", in: "aaab"), expectedOffset)
    }

    func testSearchFromAnOffsetSkipsEarlierMatches() {
        let expectedOffset = 6
        XCTAssertEqual(offset(of: "ab", in: "ab....ab", from: 1), expectedOffset)
    }

    func testMarkerMissingFromTheLineOrLongerThanItIsNotFound() {
        XCTAssertEqual([offset(of: "usage", in: "usag"), offset(of: "usage", in: "no match here")], [nil, nil])
    }

    func testForEachLineStopsBeforeAnUnterminatedLastLine() throws {
        let firstLine = "first"
        let secondLine = "second"
        let expectedOffset = Int64(firstLine.utf8.count + secondLine.utf8.count + 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("\(firstLine)\n\(secondLine)\npartial".utf8).write(to: url)

        var lines: [String] = []
        let log = try listedLog(url)
        let (offset, _) = try CostLogFiles.forEachLine(in: log, from: 0) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }

        XCTAssertEqual(lines, [firstLine, secondLine])
        XCTAssertEqual(offset, expectedOffset)
    }

    func testForEachLineResumesFromTheGivenOffset() throws {
        let firstLine = "first"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("\(firstLine)\nsecond\n".utf8).write(to: url)

        var lines: [String] = []
        let log = try listedLog(url)
        _ = try CostLogFiles.forEachLine(in: log, from: Int64(firstLine.utf8.count + 1)) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }

        XCTAssertEqual(lines, ["second"])
    }

    func testLinesLongerThanAPieceAndAcrossPiecesAreDeliveredWhole() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = ["", "a", String(repeating: "long", count: 50), "", "héllo", String(repeating: "x", count: 8), "end"]
        let complete = expected.map { $0 + "\n" }.joined()
        try Data((complete + "partial").utf8).write(to: url)
        let log = try listedLog(url)

        var checkpoints: [CostLogFile.Checkpoint?] = []
        for pieceSize in [1, 2, 7, 8, 9, 64, 1 << 20] {
            for start in [0, 1] {
                var lines: [String] = []
                let (offset, checkpoint) = try CostLogFiles.forEachLine(in: log, from: Int64(start), pieceSize: pieceSize) {
                    lines.append(String(decoding: $0, as: UTF8.self))
                }
                XCTAssertEqual(lines, Array(expected.dropFirst(start)), "pieces of \(pieceSize) from \(start)")
                XCTAssertEqual(offset, Int64(complete.utf8.count))
                checkpoints.append(checkpoint)
            }
        }
        XCTAssertNotNil(checkpoints[0])
        XCTAssertTrue(checkpoints.allSatisfy { $0 == checkpoints[0] })
    }

    func testEmptyReadSucceedsAndMissingFileThrowsWithoutDeliveringLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let empty = try listedLog(url)

        let (offset, checkpoint) = try CostLogFiles.forEachLine(in: empty, from: 0) { _ in
            XCTFail("an empty log has no lines")
        }
        XCTAssertEqual(offset, 0)
        XCTAssertNil(checkpoint)

        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try CostLogFiles.forEachLine(in: empty, from: 0) { _ in
            XCTFail("a missing log has no lines")
        })
    }

    func testLogGrowingAfterItWasListedIsReadUpToItsListedSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("first\nsec".utf8).write(to: url)
        let listed = try listedLog(url)
        let handle = try FileHandle(forWritingTo: url)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("ond\nthird\n".utf8))

        var lines: [String] = []
        let (offset, checkpoint) = try CostLogFiles.forEachLine(in: listed, from: 0) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }
        XCTAssertEqual(lines, ["first"])
        XCTAssertEqual(offset, 6)

        _ = try CostLogFiles.forEachLine(in: listedLog(url), from: offset, matching: checkpoint) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }
        XCTAssertEqual(lines, ["first", "second", "third"])

        try handle.truncate(atOffset: 3)
        try handle.close()
        XCTAssertThrowsError(try CostLogFiles.forEachLine(in: listed, from: 0) { _ in
            XCTFail("a shortened log has no trusted lines")
        })
    }

    private func listedLog(_ url: URL) throws -> CostLogFile {
        try XCTUnwrap(CostLogFiles.list(in: [url.deletingLastPathComponent()])
            .first { $0.url.lastPathComponent == url.lastPathComponent })
    }

    private static let cutoffDay = Array("2026-05-24".utf8)

    private func isDated(_ line: String) -> Bool {
        Array(line.utf8).withUnsafeBytes { CostLogLine.isDated($0, before: Self.cutoffDay) }
    }

    func testLineDatedTheDayBeforeTheCutoffIsDated() {
        XCTAssertTrue(isDated(#"{"timestamp":"2026-05-23T23:59:59.999Z"}"#))
    }

    func testLineDatedOnTheCutoffDayIsNotDated() {
        XCTAssertFalse(isDated(#"{"timestamp":"2026-05-24T00:00:00.000Z"}"#))
    }

    func testLineWithAnyTimestampOnOrAfterTheCutoffIsNotDated() {
        XCTAssertFalse(isDated(#"{"input":{"timestamp":"2020-01-01"},"timestamp":"2026-06-24T12:00:00Z"}"#))
    }

    func testLineWhoseTimestampIsSpacedNumericTruncatedOrMissingIsNotDated() {
        let lines = [#"{"timestamp": "2020-01-01T00:00:00Z"}"#, #"{"timestamp":1577836800}"#,
                     #"{"timestamp":"2020-0"#, #"{"type":"assistant"}"#]
        XCTAssertEqual(lines.map(isDated), [false, false, false, false])
    }
}
