import XCTest
@testable import Mochi

final class SpotifyLocalCoverTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SpotifyLocalCoverTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Writes a short silent MP3 with these tags.
    private func song(_ name: String, title: String? = nil, artist: String? = nil, album: String? = nil,
                      cover: String? = nil) throws -> URL {
        func bigEndian(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        func frame(_ id: String, _ body: Data) -> Data { Data(id.utf8) + bigEndian(body.count) + Data([0, 0]) + body }
        var tags = Data()
        for (id, value) in [("TIT2", title), ("TPE1", artist), ("TALB", album)] {
            if let value { tags += frame(id, Data([0]) + Data(value.utf8)) }
        }
        if let cover { tags += frame("APIC", Data([0]) + Data("image/jpeg".utf8) + Data([0, 3, 0]) + Data(cover.utf8)) }
        let size = tags.count
        let header = Data("ID3".utf8) + Data([3, 0, 0]) + Data([21, 14, 7, 0].map { UInt8((size >> $0) & 0x7F) })
        // MPEG-1 Layer III, 128 kbps, 44.1 kHz: 417 bytes a frame.
        let silence = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413)
        let file = folder.appendingPathComponent(name)
        try (header + tags + (0..<40).reduce(into: Data()) { data, _ in data += silence }).write(to: file)
        return file
    }

    private let track = MusicTrack(id: "spotify:local:Artist:Album:Song:1", title: "Song", artist: "Artist", album: "Album", durationSeconds: 1)

    func testReadsTheCoverOfThePlayingSongAndNotTheNextOne() async throws {
        let next = try song("next.mp3", title: "Next", artist: "Artist", album: "Album", cover: "next")
        let playing = try song("playing.mp3", title: "Song", artist: "Artist", album: "Album", cover: "playing")
        let both = await SpotifyLocalCover.lookup(track, in: [next, playing])
        XCTAssertEqual(both, .found(Data("playing".utf8)))
        let onlyNext = await SpotifyLocalCover.lookup(track, in: [next])
        XCTAssertEqual(onlyNext, .noFile)
    }

    func testArtistAndAlbumChooseBetweenSongsWithTheSameTitle() async throws {
        let other = try song("other.mp3", title: "Song", artist: "Someone Else", album: "Album", cover: "other")
        let playing = try song("playing.mp3", title: "Song", artist: "Artist", album: "Album", cover: "playing")
        let cover = await SpotifyLocalCover.lookup(track, in: [other, playing])
        XCTAssertEqual(cover, .found(Data("playing".utf8)))
    }

    func testSongWithoutTagsUsesItsFileNameAndTheFolderCover() async throws {
        let file = try song("Song.mp3")
        let withoutCover = await SpotifyLocalCover.lookup(track, in: [file])
        XCTAssertEqual(withoutCover, .found(nil))
        try Data("folder".utf8).write(to: folder.appendingPathComponent("cover.jpg"))
        let withCover = await SpotifyLocalCover.lookup(track, in: [file])
        XCTAssertEqual(withCover, .found(Data("folder".utf8)))
    }

    func testListsOnlyTheAudioFilesAProcessHasOpen() throws {
        let open = try song("Öpen.mp3")
        _ = try song("closed.mp3")
        let text = folder.appendingPathComponent("notes.txt")
        try Data().write(to: text)
        let handles = try [open, text].map { try FileHandle(forReadingFrom: $0) }
        defer { handles.forEach { try? $0.close() } }
        let names = SpotifyLocalCover.openAudioFiles(of: getpid())
            .filter { $0.path.contains(folder.lastPathComponent) }
            .map { $0.lastPathComponent.precomposedStringWithCanonicalMapping }
        XCTAssertEqual(names, ["Öpen.mp3"])
    }
}
