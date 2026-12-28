import XCTest
@testable import Mochi

/// Records the scripts a service would run, so tests never touch a real player.
private nonisolated final class ScriptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [String] = []
    private let responder: @Sendable (String) -> String?

    init(responder: @escaping @Sendable (String) -> String? = { _ in nil }) {
        self.responder = responder
    }

    func run(_ script: String) -> String? {
        lock.lock()
        scripts.append(script)
        lock.unlock()
        return responder(script)
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return scripts
    }

    nonisolated deinit {}
}

final class MusicParsingTests: XCTestCase {
    func testAppleMusicIDsMatchBetweenNumberAndHex() {
        let fromNumber = MusicService.appleMusicID(persistentID: NSNumber(value: Int64(0x0123_4567_89AB_CDEF)))
        let fromHex = MusicService.appleMusicID(persistentID: "0123456789abcdef")
        XCTAssertEqual(fromNumber, "applemusic:0123456789ABCDEF")
        XCTAssertEqual(fromNumber, fromHex)
    }

    func testNegativeNumbersMatchTheUnsignedHex() {
        let id = Int64(bitPattern: 0xFEDC_BA98_7654_3210)
        XCTAssertEqual(MusicService.appleMusicID(persistentID: NSNumber(value: id)), "applemusic:FEDCBA9876543210")
        XCTAssertEqual(MusicService.appleMusicID(persistentID: "FEDCBA9876543210"), "applemusic:FEDCBA9876543210")
        XCTAssertEqual(MusicService.appleMusicID(persistentID: NSNumber(value: Int64(-1))), "applemusic:FFFFFFFFFFFFFFFF")
    }

    func testShortHexIsPaddedAndGarbageFallsBackToText() {
        XCTAssertEqual(MusicService.normalizedPersistentID("1a2b"), "0000000000001A2B")
        XCTAssertEqual(MusicService.normalizedPersistentID(NSNumber(value: 0x1A2B)), "0000000000001A2B")
        XCTAssertNil(MusicService.normalizedPersistentID("not hex"))
        XCTAssertNil(MusicService.normalizedPersistentID("11112222333344445"))
        XCTAssertNil(MusicService.normalizedPersistentID(nil))
        let fallback = MusicService.appleMusicID(persistentID: nil, title: "T", artist: "A", album: "B")
        XCTAssertEqual(fallback, "applemusic:nopid:T|A|B")
    }

    func testDecodeAppleScriptData() {
        XCTAssertEqual(MusicService.decodeAppleScriptData("«data tdta89504E47»"), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(MusicService.decodeAppleScriptData("«data tdta89504e47»\n"), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertNil(MusicService.decodeAppleScriptData(""))
        XCTAssertNil(MusicService.decodeAppleScriptData("hello"))
        XCTAssertNil(MusicService.decodeAppleScriptData("«data tdta»"))
        XCTAssertNil(MusicService.decodeAppleScriptData("«data tdta89504E4»"))
        XCTAssertNil(MusicService.decodeAppleScriptData("«data tdtaZZZZ»"))
        XCTAssertNil(MusicService.decodeAppleScriptData("«data tdta89504E47"))
    }

    func testAppleMusicRefreshParsing() {
        let sep = "\u{1F}"
        let playing = ["playing", "0123456789ABCDEF", "Song", "Artist", "Album", "215.5", "42,25", "true", "all"].joined(separator: sep)
        guard case .snapshot(let snapshot) = MusicService.parseRefresh(playing, source: .appleMusic) else {
            return XCTFail("expected a snapshot")
        }
        XCTAssertTrue(snapshot.isPlaying)
        XCTAssertEqual(snapshot.track.id, "applemusic:0123456789ABCDEF")
        XCTAssertEqual(snapshot.track.source, .appleMusic)
        XCTAssertEqual(snapshot.track.durationSeconds, 215.5, "Apple Music reports seconds, not milliseconds")
        XCTAssertEqual(snapshot.positionSeconds, 42.25)
        XCTAssertEqual(snapshot.isShuffling, true)
        XCTAssertEqual(snapshot.isRepeating, true)
        XCTAssertNil(snapshot.track.artworkURL)

        let paused = ["paused", "0123456789ABCDEF", "Song", "Artist", "Album", "215.5", "0", "false", "off"].joined(separator: sep)
        guard case .snapshot(let pausedSnapshot) = MusicService.parseRefresh(paused, source: .appleMusic) else {
            return XCTFail("expected a snapshot")
        }
        XCTAssertFalse(pausedSnapshot.isPlaying)
        XCTAssertEqual(pausedSnapshot.isShuffling, false)
        XCTAssertEqual(pausedSnapshot.isRepeating, false)

        let repeatOne = paused.replacingOccurrences(of: "off", with: "one")
        guard case .snapshot(let oneSnapshot) = MusicService.parseRefresh(repeatOne, source: .appleMusic) else {
            return XCTFail("expected a snapshot")
        }
        XCTAssertEqual(oneSnapshot.isRepeating, true)
    }

    func testAppleMusicRefreshEdgeCases() {
        let sep = "\u{1F}"
        XCTAssertEqual(MusicService.parseRefresh("stopped", source: .appleMusic), .stopped)
        XCTAssertEqual(MusicService.parseRefresh("playing\(sep)x", source: .appleMusic), .invalid)
        let noTrack = ["playing", "", "", "", "", "0", "0", "false", "off"].joined(separator: sep)
        XCTAssertEqual(MusicService.parseRefresh(noTrack, source: .appleMusic), .invalid)
    }

    func testSpotifyRefreshParsingKeepsMilliseconds() {
        let sep = "\u{1F}"
        let output = ["playing", "spotify:track:abc", "Song", "Artist", "Album", "180000", "12.5", "https://example.com/a.jpg", "true", "false"].joined(separator: sep)
        guard case .snapshot(let snapshot) = MusicService.parseRefresh(output, source: .spotify) else {
            return XCTFail("expected a snapshot")
        }
        XCTAssertEqual(snapshot.track.id, "spotify:track:abc")
        XCTAssertEqual(snapshot.track.source, .spotify)
        XCTAssertEqual(snapshot.track.durationSeconds, 180)
        XCTAssertEqual(snapshot.track.artworkURL, URL(string: "https://example.com/a.jpg"))
        XCTAssertEqual(snapshot.isShuffling, true)
        XCTAssertEqual(snapshot.isRepeating, false)
    }

    func testNotificationParsingForBothSources() {
        let apple = MusicService.parseNotification([
            "Player State": "Playing", "Name": "Song", "Artist": "Artist", "Album": "Album",
            "Total Time": NSNumber(value: 215_500), "PersistentID": NSNumber(value: Int64(-1)),
        ], source: .appleMusic)
        XCTAssertEqual(apple.state, .playing)
        XCTAssertEqual(apple.track?.id, "applemusic:FFFFFFFFFFFFFFFF")
        XCTAssertEqual(apple.track?.durationSeconds, 215.5)
        XCTAssertEqual(apple.track?.source, .appleMusic)
        XCTAssertNil(apple.positionSeconds)

        let spotify = MusicService.parseNotification([
            "Player State": "Paused", "Name": "Song", "Artist": "Artist", "Album": "Album",
            "Duration": NSNumber(value: 180_000), "Track ID": "spotify:track:abc", "Playback Position": NSNumber(value: 30.5),
        ], source: .spotify)
        XCTAssertEqual(spotify.state, .paused)
        XCTAssertEqual(spotify.track?.id, "spotify:track:abc")
        XCTAssertEqual(spotify.track?.durationSeconds, 180)
        XCTAssertEqual(spotify.positionSeconds, 30.5)

        for source in MusicSource.allCases {
            let stopped = MusicService.parseNotification(["Player State": "Stopped"], source: source)
            XCTAssertEqual(stopped.state, .stopped)
            XCTAssertNil(stopped.track)
        }
    }

    func testSourceMetadata() {
        XCTAssertEqual(MusicSource.spotify.integrationEnabledKey, "spotifyIntegrationEnabled")
        XCTAssertEqual(MusicSource.appleMusic.integrationEnabledKey, "appleMusicIntegrationEnabled")
        XCTAssertEqual(MusicSource.appleMusic.bundleIdentifier, "com.apple.Music")
        XCTAssertEqual(MusicSource.appleMusic.playbackNotification.rawValue, "com.apple.Music.playerInfo")
        XCTAssertEqual(MusicService.repeatCommand(true, source: .appleMusic), "set song repeat to all")
        XCTAssertEqual(MusicService.repeatCommand(false, source: .appleMusic), "set song repeat to off")
        XCTAssertEqual(MusicService.shuffleCommand(true, source: .appleMusic), "set shuffle enabled to true")
        XCTAssertEqual(MusicService.shuffleCommand(true, source: .spotify), "set shuffling to true")
    }
}

@MainActor
final class MusicActiveSourceTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames { UserDefaults().removePersistentDomain(forName: name) }
        suiteNames = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "MusicActiveSourceTests.\(UUID().uuidString)"
        suiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func spotifyInfo(_ state: String, id: String = "spotify:track:abc") -> [AnyHashable: Any] {
        ["Player State": state, "Name": "Spotify Song", "Artist": "Artist", "Album": "Album",
         "Duration": NSNumber(value: 180_000), "Track ID": id]
    }

    private func appleInfo(_ state: String, id: Int64 = 0x0123_4567_89AB_CDEF) -> [AnyHashable: Any] {
        ["Player State": state, "Name": "Apple Song", "Artist": "Artist", "Album": "Album",
         "Total Time": NSNumber(value: 200_000), "PersistentID": NSNumber(value: id)]
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeService(
        running: @escaping @MainActor (MusicSource) -> Bool = { _ in true },
        log: ScriptLog = ScriptLog()
    ) -> MusicService {
        MusicService(isRunning: running, executeScript: { log.run($0) }, defaults: makeDefaults())
    }

    // MARK: - Spotify local files

    private static let localID = "spotify:local:Artist:Album:Song:180"
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    /// A service whose Spotify plays or pauses a local file, with each cover lookup answered in turn.
    private func makeLocalService(state: String = "playing", id: String = localID,
                                  lookups: [SpotifyLocalCover.Lookup]) -> (MusicService, ScriptLog) {
        let read = [state, id, "Song", "Artist", "Album", "180000", "10", "missing value", "false", "false"]
            .joined(separator: "\u{1F}")
        let log = ScriptLog()
        let service = MusicService(isRunning: { $0 == .spotify }, executeScript: { _ in read }, findLocalCover: { _ in
            _ = log.run("lookup")
            return lookups[min(log.all.count, lookups.count) - 1]
        }, localCoverRetryDelay: .milliseconds(5), defaults: makeDefaults())
        return (service, log)
    }

    func testLocalFileShowsItsCoverAndLooksItUpOnce() async {
        let (service, log) = makeLocalService(lookups: [.noFile, .found(Self.png)])
        await service.refresh(.spotify)
        XCTAssertNil(service.track?.artworkURL, "\"missing value\" is not a link")
        await waitUntil { service.artwork != nil }
        XCTAssertNotNil(service.artwork, "Spotify may open the file a moment after the song starts")

        await service.refresh(.spotify)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(log.all.count, 2)
        XCTAssertNotNil(service.artwork)
    }

    func testPausedLocalFileIsLookedUpAgainWhenItPlays() async {
        let (service, log) = makeLocalService(state: "paused", lookups: [.noFile, .found(Self.png)])
        await service.refresh(.spotify)
        await waitUntil { log.all.count == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(log.all.count, 1, "Spotify closes the file while paused, so don't keep looking")
        XCTAssertNil(service.artwork)

        service.apply(notificationInfo: spotifyInfo("Playing", id: Self.localID), from: .spotify)
        await waitUntil { service.artwork != nil }
        XCTAssertNotNil(service.artwork)
    }

    func testLocalCoverFoundAfterTheSongChangedIsDropped() async {
        let read = ["playing", Self.localID, "Song", "Artist", "Album", "180000", "10", "missing value", "false", "false"]
            .joined(separator: "\u{1F}")
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (results, sendResult) = AsyncStream<SpotifyLocalCover.Lookup>.makeStream()
        let service = MusicService(isRunning: { $0 == .spotify }, executeScript: { _ in read }, findLocalCover: { _ in
            signalStart.yield()
            var lookups = results.makeAsyncIterator()
            return await lookups.next() ?? .noFile
        }, defaults: makeDefaults())
        await service.refresh(.spotify)
        var starts = started.makeAsyncIterator()
        _ = await starts.next()
        service.updateTrack(MusicTrack(id: "spotify:track:abc", title: "Next", artist: "A", album: "B", durationSeconds: 100), playing: true)
        sendResult.yield(.found(Self.png))
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(service.artwork)
    }

    func testStreamedSongsNeverLookForAFile() async {
        let (service, log) = makeLocalService(id: "spotify:track:abc", lookups: [.found(Self.png)])
        await service.refresh(.spotify)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(log.all, [])
        XCTAssertNil(service.artwork)
    }

    func testPlayingNotificationFromEitherSourceBecomesActive() {
        let service = makeService()
        service.apply(notificationInfo: spotifyInfo("Playing"), from: .spotify)
        XCTAssertEqual(service.activeSource, .spotify)
        XCTAssertEqual(service.track?.source, .spotify)
        XCTAssertTrue(service.isPlaying)

        service.apply(notificationInfo: appleInfo("Playing"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .appleMusic)
        XCTAssertEqual(service.track?.id, "applemusic:0123456789ABCDEF")
        XCTAssertEqual(service.track?.durationSeconds, 200)
        XCTAssertTrue(service.isPlaying)

        service.apply(notificationInfo: spotifyInfo("Playing"), from: .spotify)
        XCTAssertEqual(service.activeSource, .spotify)
    }

    func testPausedNotificationFromInactiveSourceDoesNotSteal() {
        let service = makeService()
        service.apply(notificationInfo: spotifyInfo("Playing"), from: .spotify)
        service.apply(notificationInfo: appleInfo("Paused"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .spotify)
        XCTAssertTrue(service.isPlaying)
        service.apply(notificationInfo: appleInfo("Stopped"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .spotify)
        XCTAssertNotNil(service.track)
    }

    func testPausedSourceBecomesActiveWhenNothingIsShown() {
        let service = makeService()
        service.apply(notificationInfo: appleInfo("Paused"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .appleMusic)
        XCTAssertFalse(service.isPlaying)
        XCTAssertFalse(service.isShowingTrackChange)
    }

    func testActiveSourceStoppingFallsBackToTheOtherRunningSource() async {
        let sep = "\u{1F}"
        let spotifyRead = ["paused", "spotify:track:abc", "Spotify Song", "Artist", "Album", "180000", "10", "", "false", "false"].joined(separator: sep)
        let log = ScriptLog { script in script.contains("com.spotify.client") ? spotifyRead : nil }
        let service = makeService(log: log)
        service.apply(notificationInfo: spotifyInfo("Playing"), from: .spotify)
        service.apply(notificationInfo: appleInfo("Playing"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .appleMusic)

        service.apply(notificationInfo: appleInfo("Stopped"), from: .appleMusic)
        XCTAssertNil(service.track)
        XCTAssertNil(service.activeSource)

        await waitUntil { service.activeSource == .spotify }
        XCTAssertEqual(service.activeSource, .spotify)
        XCTAssertEqual(service.track?.id, "spotify:track:abc")
        XCTAssertFalse(service.isPlaying)
    }

    func testFallbackSkipsSourcesThatAreNotRunning() async {
        let log = ScriptLog()
        let service = makeService(running: { $0 == .appleMusic }, log: log)
        service.apply(notificationInfo: appleInfo("Playing"), from: .appleMusic)
        service.apply(notificationInfo: appleInfo("Stopped"), from: .appleMusic)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(service.activeSource)
        XCTAssertFalse(log.all.contains { $0.contains("com.spotify.client") })
    }

    func testDisabledSourceIsIgnoredAndClearedWhenDisabled() {
        let service = makeService()
        service.setEnabled(false, for: .appleMusic)
        service.apply(notificationInfo: appleInfo("Playing"), from: .appleMusic)
        XCTAssertNil(service.track)

        service.setEnabled(true, for: .appleMusic)
        service.apply(notificationInfo: appleInfo("Playing"), from: .appleMusic)
        XCTAssertEqual(service.activeSource, .appleMusic)
        service.setEnabled(false, for: .appleMusic)
        XCTAssertNil(service.track)
        XCTAssertNil(service.activeSource)
    }

    func testSourceDisabledDuringRefreshCannotRestoreItsTrack() async {
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (results, sendResult) = AsyncStream<String>.makeStream()
        let defaults = makeDefaults()
        let service = MusicService(isRunning: { $0 == .spotify }, executeScript: { _ in
            signalStart.yield()
            var reads = results.makeAsyncIterator()
            return await reads.next()
        }, defaults: defaults)
        let refresh = Task { await service.refresh(.spotify) }
        var starts = started.makeAsyncIterator()
        _ = await starts.next()
        service.setEnabled(false, for: .spotify)
        let spotifyRead = ["playing", "spotify:track:abc", "Song", "Artist", "Album", "180000", "10", "", "false", "false"]
            .joined(separator: "\u{1F}")
        sendResult.yield(spotifyRead)
        sendResult.finish()
        await refresh.value
        XCTAssertNil(service.activeSource)
        XCTAssertNil(service.track)
    }

    /// Each read supersedes the one before it, so dropping a finished read because its view
    /// went away would lose both, and with them a new song's cover.
    func testReadStillAppliesWhenItsCallerIsCancelled() async {
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (results, sendResult) = AsyncStream<String>.makeStream()
        let service = MusicService(isRunning: { $0 == .spotify }, executeScript: { _ in
            signalStart.yield()
            // Like osascript, the read finishes even when the caller is cancelled.
            return await Task.detached {
                var reads = results.makeAsyncIterator()
                return await reads.next()
            }.value
        }, defaults: makeDefaults())
        let refresh = Task { await service.refresh(.spotify) }
        var starts = started.makeAsyncIterator()
        _ = await starts.next()
        refresh.cancel()
        let spotifyRead = ["playing", "spotify:track:abc", "Song", "Artist", "Album", "180000", "10", "", "false", "false"]
            .joined(separator: "\u{1F}")
        sendResult.yield(spotifyRead)
        sendResult.finish()
        await refresh.value
        XCTAssertEqual(service.track?.id, "spotify:track:abc")
    }

    func testLyricsSynchronizeOnReturnThenWaitFiveSecondsBetweenReads() async {
        let log = ScriptLog()
        let service = makeService(log: log)
        let track = MusicTrack(id: "spotify:track:abc", title: "T", artist: "A", album: "B",
                               durationSeconds: 100, source: .spotify)
        service.updateTrack(track, playing: true)

        await LyricsColumnView.keepPositionInSync(music: service, isAnimationPaused: true) { _ in
            XCTFail("Paused lyrics should not schedule another read")
            throw CancellationError()
        }
        XCTAssertTrue(log.all.isEmpty)

        var waits = 0
        await LyricsColumnView.keepPositionInSync(music: service, isAnimationPaused: false) { length in
            waits += 1
            XCTAssertEqual(length, .seconds(5))
            XCTAssertEqual(log.all.count, waits, "Read the position before starting the wait")
            if waits == 2 { throw CancellationError() }
        }
        XCTAssertEqual(log.all, Array(repeating: MusicService.refreshScript(for: .spotify), count: 2))
    }

    func testEnablingAPlayerStartsTheServiceWhenEveryPlayerWasOff() async {
        let defaults = makeDefaults()
        for source in MusicSource.allCases { defaults.set(false, forKey: source.integrationEnabledKey) }
        let sep = "\u{1F}"
        let appleRead = ["playing", "0123456789ABCDEF", "Apple Song", "Artist", "Album", "200", "5", "false", "off"].joined(separator: sep)
        let log = ScriptLog { script in script.contains("com.apple.Music") && script.contains("player state") ? appleRead : nil }
        let service = MusicService(isRunning: { $0 == .appleMusic }, executeScript: { log.run($0) }, defaults: defaults)
        service.start()
        defer { service.stop() }
        XCTAssertNil(service.track)

        service.setEnabled(true, for: .appleMusic)
        await waitUntil { service.activeSource == .appleMusic }
        XCTAssertEqual(service.track?.id, "applemusic:0123456789ABCDEF")
        XCTAssertTrue(service.isPlaying)
    }

    func testSettingsAreStoredPerSourceWithSpotifyKeyUnchanged() {
        let defaults = makeDefaults()
        defaults.set(false, forKey: "spotifyIntegrationEnabled")
        let service = MusicService(isRunning: { _ in true }, executeScript: { _ in nil }, defaults: defaults)
        XCTAssertFalse(service.isEnabled(.spotify))
        XCTAssertTrue(service.isEnabled(.appleMusic))
        service.setEnabled(false, for: .appleMusic)
        XCTAssertEqual(defaults.object(forKey: "appleMusicIntegrationEnabled") as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: "spotifyIntegrationEnabled") as? Bool, false)
    }

    func testCommandsAreNeverSentToAPlayerThatIsNotRunning() async {
        let log = ScriptLog()
        let service = makeService(running: { _ in false }, log: log)
        service.updateTrack(MusicTrack(id: "applemusic:0123456789ABCDEF", title: "T", artist: "A", album: "B", durationSeconds: 100, source: .appleMusic), playing: true)
        service.togglePlayPause()
        service.nextTrack()
        service.previousTrack()
        service.toggleShuffle()
        service.toggleRepeat()
        service.seek(to: 10)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(log.all, [])
    }

    func testCommandsGoToTheActivePlayer() async {
        let log = ScriptLog()
        let service = makeService(log: log)
        service.updateTrack(MusicTrack(id: "applemusic:0123456789ABCDEF", title: "T", artist: "A", album: "B", durationSeconds: 100, source: .appleMusic), playing: true)
        service.nextTrack()
        service.toggleRepeat()
        await waitUntil { log.all.count >= 4 }
        XCTAssertTrue(log.all.contains("tell application id \"com.apple.Music\" to next track"))
        XCTAssertTrue(log.all.contains("tell application id \"com.apple.Music\" to set song repeat to all"))
        XCTAssertFalse(log.all.contains { $0.contains("com.spotify.client") })
    }

    func testRefreshScriptsNeverLaunchOrReferenceTheOtherPlayer() {
        XCTAssertTrue(MusicService.refreshScript(for: .appleMusic).hasPrefix("tell application id \"com.apple.Music\""))
        XCTAssertTrue(MusicService.refreshScript(for: .spotify).hasPrefix("tell application id \"com.spotify.client\""))
        XCTAssertTrue(MusicService.appleMusicArtworkScript.contains("raw data of artwork 1 of current track"))
    }
}
