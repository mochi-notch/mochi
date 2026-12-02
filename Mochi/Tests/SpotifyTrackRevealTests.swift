import XCTest
@testable import Mochi

@MainActor
final class SpotifyTrackRevealTests: XCTestCase {
    private func track(_ id: String) -> SpotifyTrack {
        SpotifyTrack(id: id, title: id, artist: "Artist", album: "Album", durationSeconds: 180)
    }

    func testInitialTrackAndMetadataRefreshDoNotReveal() {
        let service = SpotifyService()
        service.updateTrack(track("one"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
        var refreshed = track("one")
        refreshed.title = "Updated title"
        service.updateTrack(refreshed, playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testTrackChangeRevealsAndPauseDismisses() {
        let service = SpotifyService()
        service.updateTrack(track("one"), playing: true)
        service.updateTrack(track("two"), playing: true)
        XCTAssertTrue(service.isShowingTrackChange)
        service.updateTrack(track("two"), playing: false)
        XCTAssertFalse(service.isShowingTrackChange)
        service.updateTrack(track("two"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testRapidSkippingRestartsRevealDeadline() async throws {
        let service = SpotifyService()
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
        let service = SpotifyService()
        service.updateTrack(track("first"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
        var metadata = track("first")
        metadata.title = "Updated title"
        service.updateTrack(metadata, playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testTrackChangeRevealsAndPauseCancels() {
        let service = SpotifyService()
        service.updateTrack(track("first"), playing: true)
        service.updateTrack(track("second"), playing: true)
        XCTAssertTrue(service.isShowingTrackChange)
        service.updateTrack(track("second"), playing: false)
        XCTAssertFalse(service.isShowingTrackChange)
        service.updateTrack(track("second"), playing: true)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testRapidSkipsRestartDismissal() async throws {
        let service = SpotifyService()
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
