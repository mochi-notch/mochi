import XCTest
@testable import Mochi

@MainActor
final class MusicPauseTests: XCTestCase {
    func testStoppingIntegrationRejectsAnInFlightPlaybackRead() async throws {
        let fixture = DelayedSpotifyFixture()
        let service = MusicService(isRunning: { _ in true }, executeScript: { await fixture.run($0) })
        service.updateTrack(MusicTrack(id: "id", title: "Test", artist: "Artist", album: "Album", durationSeconds: 180), playing: true)
        let read = Task { await service.refresh() }
        for _ in 0..<100 {
            if await fixture.readStarted { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let started = await fixture.readStarted
        guard started else { read.cancel(); return XCTFail("Read never started") }
        service.stop()
        await fixture.releaseRead()
        await read.value
        XCTAssertNil(service.track)
        XCTAssertFalse(service.isPlaying)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testNotchPauseRejectsAReadStartedBeforeTheClick() async throws {
        let fixture = DelayedSpotifyFixture()
        let service = MusicService(isRunning: { _ in true }, executeScript: { await fixture.run($0) })
        service.updateTrack(MusicTrack(id: "id", title: "Test", artist: "Artist", album: "Album", durationSeconds: 180), playing: true)
        let oldRead = Task { await service.refresh() }
        for _ in 0..<100 {
            if await fixture.readStarted { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let started = await fixture.readStarted
        guard started else { oldRead.cancel(); return XCTFail("Read never started") }
        try await Task.sleep(for: .milliseconds(20))
        let positionBeforePause = service.currentPosition(at: Date())
        service.togglePlayPause()
        XCTAssertFalse(service.isPlaying, "Pause must take effect before Spotify responds")
        XCTAssertGreaterThanOrEqual(service.positionSeconds, positionBeforePause)
        // Hold the pause command's reply, so no post-click refresh can hide this race.
        await fixture.releaseRead()
        await oldRead.value
        XCTAssertFalse(service.isPlaying, "The old playing snapshot must not undo the click")
        await fixture.releasePause()
    }

    func testPausedWaveformIsFlatAtEveryTimeAndBarIndex() {
        for time in [0.0, 1.25, 90, 10_000] {
            for index in 0..<7 {
                XCTAssertEqual(WaveformLevels.height(index: index, count: 7, time: time, availableHeight: 20, isPlaying: false, reduceMotion: false), 2)
                XCTAssertEqual(WaveformLevels.height(index: index, count: 7, time: time, availableHeight: 20, isPlaying: true, reduceMotion: true), 2)
            }
        }
    }
}

private actor DelayedSpotifyFixture {
    private(set) var readStarted = false
    private var first = true
    private var playing = true
    private var readContinuation: CheckedContinuation<Void, Never>?
    private var pauseContinuation: CheckedContinuation<Void, Never>?
    private var pauseReleased = false
    func run(_ script: String) async -> String? {
        if script.contains(" to playpause") {
            playing = false
            if !pauseReleased { await withCheckedContinuation { pauseContinuation = $0 } }
            return nil
        }
        let state = playing ? "playing" : "paused"
        if first {
            first = false
            readStarted = true
            await withCheckedContinuation { readContinuation = $0 }
        }
        return [state, "id", "Test", "Artist", "Album", "180000", "45", "", "false", "false"].joined(separator: "\u{1F}")
    }
    func releaseRead() { readContinuation?.resume(); readContinuation = nil }
    func releasePause() { pauseReleased = true; pauseContinuation?.resume(); pauseContinuation = nil }
}
