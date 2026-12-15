import XCTest
@testable import Mochi

@MainActor
final class MusicTrackRevealTests: XCTestCase {
    private func track(_ id: String) -> MusicTrack {
        MusicTrack(id: id, title: id, artist: "Artist", album: "Album", durationSeconds: 180)
    }

    func testInitialTrackAndMetadataRefreshDoNotReveal() {
        let service = MusicService()
        service.updateTrack(track("one"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
        var refreshed = track("one")
        refreshed.title = "Updated title"
        service.updateTrack(refreshed, playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testTrackChangeRevealsAndPauseDismisses() {
        let service = MusicService()
        service.updateTrack(track("one"), playing: true)
        service.updateTrack(track("two"), playing: true)
        XCTAssertTrue(service.isShowingTrackChange)
        service.updateTrack(track("two"), playing: false)
        XCTAssertFalse(service.isShowingTrackChange)
        service.updateTrack(track("two"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testRapidSkippingRestartsRevealDeadline() async throws {
        let service = MusicService()
        service.updateTrack(track("one"), playing: true)
        service.updateTrack(track("two"), playing: true)
        try await Task.sleep(for: .milliseconds(900))
        service.updateTrack(track("three"), playing: true)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(service.isShowingTrackChange)
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testStartupAndMetadataRefreshDoNotReveal() {
        let service = MusicService()
        service.updateTrack(track("first"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
        var metadata = track("first")
        metadata.title = "Updated title"
        service.updateTrack(metadata, playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testTrackChangeRevealsAndPauseCancels() {
        let service = MusicService()
        service.updateTrack(track("first"), playing: true)
        service.updateTrack(track("second"), playing: true)
        XCTAssertTrue(service.isShowingTrackChange)
        service.updateTrack(track("second"), playing: false)
        XCTAssertFalse(service.isShowingTrackChange)
        service.updateTrack(track("second"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testRapidSkipsRestartDismissal() async throws {
        let service = MusicService()
        service.updateTrack(track("first"), playing: true)
        service.updateTrack(track("second"), playing: true)
        try await Task.sleep(for: .milliseconds(900))
        service.updateTrack(track("third"), playing: true)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(service.isShowingTrackChange)
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertFalse(service.isShowingTrackChange)
    }
}
