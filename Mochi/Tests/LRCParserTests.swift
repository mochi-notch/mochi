import XCTest
@testable import Mochi

final class LRCParserTests: XCTestCase {
    func testParsesTimestampsInOrder() {
        let lines = LRCParser.parse("""
        [ar:Someone]
        [ti:A Song]
        [00:01.50] First
        [00:03.25]Second
        [00:05.00] Third
        """)
        XCTAssertEqual(lines.map(\.text), ["First", "Second", "Third"])
        XCTAssertEqual(lines.map(\.time), [1.5, 3.25, 5])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
    }

    func testRepeatedTimestampsShareOneLine() {
        let lines = LRCParser.parse("""
        [00:01.00] Verse
        [00:02.00][00:04.00] Chorus
        [00:03.00] Bridge
        """)
        XCTAssertEqual(lines.map(\.text), ["Verse", "Chorus", "Bridge", "Chorus"])
    }

    func testOffsetMakesLyricsEarlier() {
        let lines = LRCParser.parse("""
        [offset:+500]
        [00:01.00] One
        [00:02.00] Two
        """)
        XCTAssertEqual(lines.map(\.time), [0.5, 1.5])
    }

    func testStripsWordTimings() {
        let lines = LRCParser.parse("[00:01.00] <00:01.00>Hello <00:01.50>world")
        XCTAssertEqual(lines.first?.text, "Hello world")
    }

    func testLateStartOpensOnABreak() {
        let lines = LRCParser.parse("""
        [00:12.00] First words
        [00:14.00] More
        """)
        XCTAssertEqual(lines.first, LyricLine(id: 0, time: 0, text: ""))
        XCTAssertEqual(lines.count, 3)
    }

    func testLongGapGetsABreakAndBreaksDoNotRepeat() {
        let lines = LRCParser.parse("""
        [00:01.00] Before the solo
        [00:30.00] After the solo
        [00:31.00]
        [00:32.00]
        [00:33.00] End
        """)
        XCTAssertEqual(lines.map(\.text), ["Before the solo", "", "After the solo", "", "End"])
        XCTAssertEqual(lines[1].time, 1 + LRCParser.breakDelay)
    }

    func testTrailingBreakIsDropped() {
        let lines = LRCParser.parse("""
        [00:01.00] Last line
        [00:04.00]
        """)
        XCTAssertEqual(lines.map(\.text), ["Last line"])
    }

    func testTextWithoutTimestampsIsEmpty() {
        XCTAssertEqual(LRCParser.parse("Just words\nNo times"), [])
        XCTAssertEqual(LRCParser.parse(""), [])
    }

    func testIndexFindsTheLineBeingSung() {
        let lines = LRCParser.parse("""
        [00:01.00] One
        [00:02.00] Two
        [00:04.00] Three
        """)
        XCTAssertNil(LRCParser.index(at: 0.5, in: lines))
        XCTAssertEqual(LRCParser.index(at: 1, in: lines), 0)
        XCTAssertEqual(LRCParser.index(at: 3.9, in: lines), 1)
        XCTAssertEqual(LRCParser.index(at: 4, in: lines), 2)
        XCTAssertEqual(LRCParser.index(at: 400, in: lines), 2)
        XCTAssertNil(LRCParser.index(at: 1, in: []))
    }
}
