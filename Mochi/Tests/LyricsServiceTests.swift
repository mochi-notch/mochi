import XCTest
@testable import Mochi

@MainActor
final class LyricsServiceTests: XCTestCase {
    func testSyncedCacheBecomesLines() {
        let cached = CachedLyrics(kind: .synced, text: "[00:01.00] Hi\n[00:02.00] There", fetchedAt: Date())
        guard case .synced(let lines) = cached.state else { return XCTFail("expected synced lines") }
        XCTAssertEqual(lines.map(\.text), ["Hi", "There"])
    }

    func testSyncedTextWithNoTimestampsIsUnavailable() {
        let cached = CachedLyrics(kind: .synced, text: "no times here", fetchedAt: Date())
        XCTAssertEqual(cached.state, .unavailable)
    }

    func testPlainAndInstrumental() {
        XCTAssertEqual(CachedLyrics(kind: .plain, text: "a\nb", fetchedAt: Date()).state, .plain(["a", "b"]))
        XCTAssertEqual(CachedLyrics(kind: .plain, text: "  \n", fetchedAt: Date()).state, .unavailable)
        XCTAssertEqual(CachedLyrics(kind: .instrumental, text: nil, fetchedAt: Date()).state, .instrumental)
    }

    func testMissingLyricsAreRetriedAfterADay() {
        let now = Date()
        let missing = CachedLyrics(kind: .missing, text: nil, fetchedAt: now.addingTimeInterval(-60))
        XCTAssertTrue(missing.isFresh(at: now))
        XCTAssertFalse(missing.isFresh(at: now.addingTimeInterval(CachedLyrics.missingRetryInterval)))
        let found = CachedLyrics(kind: .synced, text: "", fetchedAt: .distantPast)
        XCTAssertTrue(found.isFresh(at: now), "found lyrics never expire")
    }

    func testOnlyWordsCountAsLyrics() {
        XCTAssertTrue(LyricsState.synced([]).hasLyrics)
        XCTAssertTrue(LyricsState.plain(["a"]).hasLyrics)
        XCTAssertFalse(LyricsState.loading.hasLyrics)
        XCTAssertFalse(LyricsState.instrumental.hasLyrics)
        XCTAssertFalse(LyricsState.unavailable.hasLyrics)
    }

    func testLyricsModeNeedsThePlayerATrackAndWords() {
        let lines = LyricsState.synced([LyricLine(id: 0, time: 0, text: "x")])
        XCTAssertTrue(LyricsPresentation.isShowing(fullPlayer: true, lyricsRequested: true, hasTrack: true, state: lines))
        XCTAssertTrue(LyricsPresentation.isShowing(fullPlayer: true, lyricsRequested: true, hasTrack: true, state: .loading),
                      "stays open while the next song's lyrics load")
        XCTAssertFalse(LyricsPresentation.isShowing(fullPlayer: false, lyricsRequested: true, hasTrack: true, state: lines))
        XCTAssertFalse(LyricsPresentation.isShowing(fullPlayer: true, lyricsRequested: false, hasTrack: true, state: lines))
        XCTAssertFalse(LyricsPresentation.isShowing(fullPlayer: true, lyricsRequested: true, hasTrack: false, state: lines))
        XCTAssertFalse(LyricsPresentation.isShowing(fullPlayer: true, lyricsRequested: true, hasTrack: true, state: .unavailable))
    }

    func testCacheKeyIsASafeFileName() {
        XCTAssertEqual(LyricsService.cacheKey(for: "spotify:track:4uLU6hMCjMI75M1A2tKUQC"), "spotify_track_4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertFalse(LyricsService.cacheKey(for: "../../etc/passwd").contains("/"))
    }

    func testDimmingFallsOffAwayFromTheSungLine() {
        XCTAssertEqual(LyricLinesView.opacity(distance: 0), 1)
        XCTAssertGreaterThan(LyricLinesView.opacity(distance: 1), LyricLinesView.opacity(distance: 2))
        XCTAssertGreaterThan(LyricLinesView.opacity(distance: 2), LyricLinesView.opacity(distance: 5))
    }

    func testAppleMusicTracksCanHaveLyrics() {
        let song = MusicTrack(id: "applemusic:0123456789ABCDEF", title: "Song", artist: "Artist", album: "Album", durationSeconds: 200, source: .appleMusic)
        XCTAssertTrue(LyricsService.canHaveLyrics(song))
        var untitled = song
        untitled.title = ""
        XCTAssertFalse(LyricsService.canHaveLyrics(untitled))
        let ad = MusicTrack(id: "spotify:ad:1", title: "Ad", artist: "Spotify", album: "", durationSeconds: 30)
        XCTAssertFalse(LyricsService.canHaveLyrics(ad))
    }

    func testAppleMusicCacheKeyIsASafeFileName() {
        XCTAssertEqual(LyricsService.cacheKey(for: "applemusic:0123456789ABCDEF"), "applemusic_0123456789ABCDEF")
    }

    func testDiskCacheDropsTheOldestLyricsPastItsLimit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-lyrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, name) in ["oldest", "middle", "newest"].enumerated() {
            let file = folder.appendingPathComponent("\(name).json")
            try Data(count: 1000).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index + 1) * 1000)], ofItemAtPath: file.path)
        }
        try Data(count: 9000).write(to: folder.appendingPathComponent("not-lyrics.txt"))

        LyricsService.pruneDiskCache(in: folder, toBytes: 2500)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["middle.json", "newest.json", "not-lyrics.txt"])
    }
}
