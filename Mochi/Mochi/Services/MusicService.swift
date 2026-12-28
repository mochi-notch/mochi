import AppKit
import Combine
import SwiftUI
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "MusicService")

/// A desktop player Mochi can show. Both are read through local notifications and AppleScript:
/// no accounts, API keys or web APIs.
enum MusicSource: String, CaseIterable, Sendable {
    case spotify
    case appleMusic

    nonisolated var bundleIdentifier: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .appleMusic: "com.apple.Music"
        }
    }

    var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        }
    }

    var playbackNotification: Notification.Name {
        switch self {
        case .spotify: Notification.Name("com.spotify.client.PlaybackStateChanged")
        case .appleMusic: Notification.Name("com.apple.Music.playerInfo")
        }
    }

    /// The Spotify key predates Apple Music and keeps its name so existing settings carry over.
    var integrationEnabledKey: String {
        switch self {
        case .spotify: "spotifyIntegrationEnabled"
        case .appleMusic: "appleMusicIntegrationEnabled"
        }
    }

    /// Whether the user's setting allows this source (on unless turned off).
    func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: integrationEnabledKey) as? Bool ?? true
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }
}

struct MusicTrack: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var durationSeconds: Double
    var artworkURL: URL?
    var source: MusicSource = .spotify
}

enum MusicPlayerState: Equatable {
    case playing, paused, stopped
}

/// What a playback notification says, independent of what Mochi is showing.
struct MusicNotificationUpdate: Equatable {
    var state: MusicPlayerState
    /// Nil when the player stopped.
    var track: MusicTrack?
    /// Seconds into the song, when the player reports it (Spotify does, Apple Music does not).
    var positionSeconds: Double?
}

/// A full read of the player from AppleScript.
struct MusicSnapshot: Equatable {
    var track: MusicTrack
    var isPlaying: Bool
    var positionSeconds: Double
    var isShuffling: Bool?
    var isRepeating: Bool?
}

enum MusicRefreshResult: Equatable {
    case stopped
    case snapshot(MusicSnapshot)
    case invalid
}

/// Talks to the Spotify and Apple Music desktop apps on this Mac. Track changes come from the
/// notifications the players post locally, and controls go through AppleScript (macOS asks once
/// to allow controlling each app). One player is "active" at a time; views just observe this
/// object. The only network request is downloading Spotify's album art from its image CDN
/// (Apple Music art is read from the app, and art for Spotify's local files from the file itself;
/// lyrics are looked up separately by LyricsService).
/// A player that is not running is never launched.
@MainActor
final class MusicService: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = MusicService()

    @Published private(set) var track: MusicTrack?
    /// The player whose track is shown.
    @Published private(set) var activeSource: MusicSource?
    @Published private(set) var isPlaying = false
    @Published private(set) var isShuffling = false
    @Published private(set) var isRepeating = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var positionSeconds: Double = 0
    /// Colours from the album art for the waveform and player accents.
    @Published private(set) var palette: WaveformPalette = .fallback
    @Published private(set) var isShowingTrackChange = false
    private var trackChangeTask: Task<Void, Never>?
    private var positionUpdatedAt = Date()
    private var playbackRevision: UInt64 = 0
    private var refreshGeneration: UInt64 = 0
    private var refreshingSource: MusicSource?

    private let isRunning: @MainActor (MusicSource) -> Bool
    private let executeScript: @Sendable (String) async -> String?
    private let findLocalCover: @Sendable (MusicTrack) async -> SpotifyLocalCover.Lookup
    private let localCoverRetryDelay: Duration
    private let defaults: UserDefaults
    private var enabledSources: Set<MusicSource>

    init(
        isRunning: @escaping @MainActor (MusicSource) -> Bool = { $0.isRunning },
        executeScript: @escaping @Sendable (String) async -> String? = { await MusicService.runAppleScript($0) },
        findLocalCover: @escaping @Sendable (MusicTrack) async -> SpotifyLocalCover.Lookup = { await SpotifyLocalCover.lookup($0) },
        localCoverRetryDelay: Duration = .milliseconds(500),
        defaults: UserDefaults = .standard
    ) {
        self.isRunning = isRunning
        self.executeScript = executeScript
        self.findLocalCover = findLocalCover
        self.localCoverRetryDelay = localCoverRetryDelay
        self.defaults = defaults
        self.enabledSources = Set(MusicSource.allCases.filter { $0.isEnabled(in: defaults) })
    }

    /// Metadata/artwork refreshes and pause/resume do not retrigger the reveal.
    func updateTrack(_ newTrack: MusicTrack, playing: Bool) {
        playbackRevision &+= 1
        let changed = track?.id != newTrack.id
        let shouldReveal = track != nil && changed && playing
        if changed {
            artworkTask?.cancel()
            artwork = nil
            loadedArtworkKey = nil
        }
        activeSource = newTrack.source
        track = newTrack
        isPlaying = playing
        if shouldReveal {
            trackChangeTask?.cancel()
            isShowingTrackChange = true
            trackChangeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.isShowingTrackChange = false
            }
        }
        if !playing {
            trackChangeTask?.cancel()
            isShowingTrackChange = false
        }
    }

    private var observers: [MusicSource: [(NotificationCenter, NSObjectProtocol)]] = [:]
    private var terminateObserver: (NotificationCenter, NSObjectProtocol)?
    private var artworkTask: Task<Void, Never>?
    /// What the shown artwork was loaded for: the URL for Spotify, the track id for
    /// Apple Music and Spotify's local files.
    private var loadedArtworkKey: String?
    private var started = false

    /// The player apps installed on this Mac, Spotify first.
    var installedSources: [MusicSource] { MusicSource.allCases.filter(\.isInstalled) }

    // MARK: - Lifecycle

    /// Starts listening to every source whose setting is on (re-read from the settings each time).
    func start() {
        enabledSources = Set(MusicSource.allCases.filter { $0.isEnabled(in: defaults) })
        guard !enabledSources.isEmpty, !started else { return }
        started = true

        for source in MusicSource.allCases where enabledSources.contains(source) {
            observe(source)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let quitToken = workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let source = MusicSource.allCases.first(where: { $0.bundleIdentifier == app?.bundleIdentifier }) else { return }
            MainActor.assumeIsolated { self?.sourceStopped(source) }
        }
        terminateObserver = (workspace, quitToken)

        if enabledSources.contains(where: { isRunning($0) }) {
            Task { await refresh() }
        }
    }

    func stop() {
        for (_, entries) in observers {
            for (center, token) in entries { center.removeObserver(token) }
        }
        observers.removeAll()
        if let (center, token) = terminateObserver { center.removeObserver(token) }
        terminateObserver = nil
        started = false
        clear()
    }

    /// Turns one player on or off and saves the setting. Turning it off stops listening to it and
    /// hides its track; the other player takes over if it is running.
    func setEnabled(_ enabled: Bool, for source: MusicSource) {
        defaults.set(enabled, forKey: source.integrationEnabledKey)
        if enabled {
            enabledSources.insert(source)
            // With every player off at launch the service never started, so start it now.
            guard started else { return start() }
            observe(source)
            if isRunning(source) { Task { await refresh(source) } }
        } else {
            enabledSources.remove(source)
            if refreshingSource == source {
                refreshGeneration &+= 1
                refreshingSource = nil
            }
            stopObserving(source)
            if activeSource == source { sourceStopped(source) }
        }
    }

    func isEnabled(_ source: MusicSource) -> Bool { enabledSources.contains(source) }

    private func observe(_ source: MusicSource) {
        guard observers[source] == nil else { return }
        let distributed = DistributedNotificationCenter.default()
        let token = distributed.addObserver(forName: source.playbackNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self?.apply(notificationInfo: info, from: source) }
        }
        observers[source] = [(distributed, token)]
    }

    private func stopObserving(_ source: MusicSource) {
        for (center, token) in observers[source] ?? [] { center.removeObserver(token) }
        observers[source] = nil
    }

    /// Where the song is now, counting time since the last update while playing.
    func currentPosition(at date: Date) -> Double {
        guard let track else { return 0 }
        let position = isPlaying
            ? positionSeconds + date.timeIntervalSince(positionUpdatedAt)
            : positionSeconds
        return min(max(0, position), track.durationSeconds)
    }

    // MARK: - Controls

    func togglePlayPause() {
        let position = currentPosition(at: Date())
        playbackRevision &+= 1
        isPlaying.toggle()
        setPosition(position)
        if !isPlaying {
            trackChangeTask?.cancel()
            isShowingTrackChange = false
        }
        send("playpause")
    }

    func nextTrack() { send("next track") }

    func toggleShuffle() {
        isShuffling.toggle()
        guard let source = activeSource else { return }
        send(Self.shuffleCommand(isShuffling, source: source))
    }

    func toggleRepeat() {
        isRepeating.toggle()
        guard let source = activeSource else { return }
        send(Self.repeatCommand(isRepeating, source: source))
    }

    func previousTrack() { send("previous track") }

    /// Jumps to a point in the song, e.g. a tapped lyric line.
    func seek(to seconds: Double) {
        guard let track else { return }
        let target = min(max(0, seconds), track.durationSeconds)
        playbackRevision &+= 1
        setPosition(target)
        // %f ignores the user's locale, so the decimal point is always a dot for AppleScript.
        send("set player position to \(String(format: "%.2f", target))")
    }

    /// Brings a player to the front. Opening is the one case where launching it is intended.
    func open(_ source: MusicSource) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Opens the player whose track is shown, or else Spotify if installed, else Apple Music.
    func openActivePlayer() {
        guard let source = activeSource ?? installedSources.first else { return }
        open(source)
    }

    nonisolated static func shuffleCommand(_ on: Bool, source: MusicSource) -> String {
        switch source {
        case .spotify: "set shuffling to \(on)"
        case .appleMusic: "set shuffle enabled to \(on)"
        }
    }

    nonisolated static func repeatCommand(_ on: Bool, source: MusicSource) -> String {
        switch source {
        case .spotify: "set repeating to \(on)"
        case .appleMusic: "set song repeat to \(on ? "all" : "off")"
        }
    }

    private func send(_ command: String) {
        // Never launch a player just to send it a command.
        guard let source = activeSource, isRunning(source) else { return }
        Task {
            _ = await executeScript("tell application id \"\(source.bundleIdentifier)\" to \(command)")
            await refresh(source)
        }
    }

    // MARK: - Active player

    /// Applies a playback notification. Exposed to the module so tests can drive it directly.
    func apply(notificationInfo info: [AnyHashable: Any], from source: MusicSource) {
        guard enabledSources.contains(source) else { return }
        let update = Self.parseNotification(info, source: source)
        guard update.state != .stopped, var newTrack = update.track else {
            sourceStopped(source)
            return
        }

        if source != activeSource {
            // A paused or metadata notification never takes over from a player that has a track.
            if update.state != .playing, track != nil { return }
            clear()
        }

        if track?.id == newTrack.id { newTrack.artworkURL = track?.artworkURL }
        let wasPlaying = isPlaying
        let trackChanged = newTrack.id != track?.id
        let position = update.positionSeconds ?? (trackChanged ? 0 : currentPosition(at: Date()))
        let playing = update.state == .playing
        updateTrack(newTrack, playing: playing)
        setPosition(position)

        switch source {
        case .spotify:
            // The notification has no artwork, so ask the app for it.
            if trackChanged || newTrack.artworkURL == nil {
                Task { await refresh(source) }
            }
        case .appleMusic:
            // No position in the notification either, so read it when something changed.
            loadAppleMusicArtwork(for: newTrack.id)
            if trackChanged || wasPlaying != playing {
                Task { await refresh(source) }
            }
        }
    }

    /// The player stopped or quit. If it was the one shown, clear and let the other take over.
    private func sourceStopped(_ source: MusicSource) {
        guard activeSource == source else { return }
        clear()
        for other in MusicSource.allCases where other != source && enabledSources.contains(other) && isRunning(other) {
            Task { await refresh(other) }
        }
    }

    /// Shows a full read from `snapshot`'s player, unless another player's track should stay.
    private func adopt(_ snapshot: MusicSnapshot) {
        let source = snapshot.track.source
        if source != activeSource {
            // Another player only takes over if nothing is shown, or it plays while the shown one does not.
            guard track == nil || (snapshot.isPlaying && !isPlaying) else { return }
            clear()
        }
        updateTrack(snapshot.track, playing: snapshot.isPlaying)
        if let shuffling = snapshot.isShuffling { isShuffling = shuffling }
        if let repeating = snapshot.isRepeating { isRepeating = repeating }
        setPosition(snapshot.positionSeconds)
        switch source {
        case .spotify where SpotifyLocalCover.isLocal(snapshot.track.id): loadLocalCover(for: snapshot.track)
        case .spotify: loadArtwork(from: snapshot.track.artworkURL)
        case .appleMusic: loadAppleMusicArtwork(for: snapshot.track.id)
        }
    }

    // MARK: - Refresh

    /// Re-reads the shown player, or every enabled one while nothing is shown.
    func refresh() async {
        if let activeSource {
            await refresh(activeSource)
        } else {
            for source in MusicSource.allCases { await refresh(source) }
        }
    }

    /// Reads the full current state from one player. Does nothing if it is off or not running.
    func refresh(_ source: MusicSource) async {
        guard !Task.isCancelled, enabledSources.contains(source) else { return }
        refreshGeneration &+= 1
        let requestGeneration = refreshGeneration
        let requestRevision = playbackRevision
        refreshingSource = source
        defer {
            if requestGeneration == refreshGeneration { refreshingSource = nil }
        }
        guard isRunning(source) else {
            sourceStopped(source)
            return
        }
        guard let output = await executeScript(Self.refreshScript(for: source)),
              enabledSources.contains(source),
              requestGeneration == refreshGeneration,
              requestRevision == playbackRevision else { return }
        switch Self.parseRefresh(output, source: source) {
        case .stopped: sourceStopped(source)
        case .invalid: return
        case .snapshot(let snapshot): adopt(snapshot)
        }
    }

    private func setPosition(_ seconds: Double) {
        positionSeconds = seconds
        positionUpdatedAt = Date()
    }

    private func clear() {
        playbackRevision &+= 1
        refreshGeneration &+= 1
        refreshingSource = nil
        trackChangeTask?.cancel()
        isShowingTrackChange = false
        track = nil
        activeSource = nil
        isPlaying = false
        artwork = nil
        palette = .fallback
        loadedArtworkKey = nil
        artworkTask?.cancel()
        setPosition(0)
    }

    // MARK: - Artwork

    private func loadArtwork(from url: URL?) {
        guard let url else {
            // Keep art already loaded for this song when a later read leaves the link out.
            if loadedArtworkKey == nil { showNoArtwork() }
            return
        }
        guard url.absoluteString != loadedArtworkKey else { return }
        loadedArtworkKey = url.absoluteString
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled else { return }
                await self?.showArtwork(data)
            } catch {
                logger.debug("Artwork download failed: \(error.localizedDescription, privacy: .public)")
                guard !Task.isCancelled else { return }
                self?.showNoArtwork()
            }
        }
    }

    /// Apple Music has no artwork URL, so ask the app for the picture itself, once per track.
    private func loadAppleMusicArtwork(for trackID: String) {
        guard loadedArtworkKey != trackID else { return }
        loadedArtworkKey = trackID
        artworkTask?.cancel()
        guard isRunning(.appleMusic) else { return }
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let output = await self.executeScript(Self.appleMusicArtworkScript)
            guard !Task.isCancelled, self.track?.id == trackID else { return }
            let cover = await Task.detached(priority: .utility) { () -> (NSImage, WaveformPalette?)? in
                guard let output, let data = Self.decodeAppleScriptData(output),
                      let image = NSImage(data: data) else { return nil }
                return (image, AlbumColorPicker.palette(fromImageData: data))
            }.value
            guard !Task.isCancelled, self.track?.id == trackID else { return }
            guard let (image, palette) = cover else { return self.showNoArtwork() }
            self.showArtwork(image, palette: palette)
        }
    }

    /// Spotify can take a moment to open a song's file, and closes it while paused. If it isn't
    /// open yet, this tries a few more times while the song plays, then again on the next play.
    private func loadLocalCover(for track: MusicTrack) {
        guard loadedArtworkKey != track.id else { return }
        loadedArtworkKey = track.id
        artworkTask?.cancel()
        artworkTask = Task { [weak self, findLocalCover, localCoverRetryDelay] in
            for attempt in 1...4 {
                let lookup = await Task.detached(priority: .utility) { await findLocalCover(track) }.value
                guard !Task.isCancelled else { return }
                if case .found(let cover) = lookup {
                    if let cover { await self?.showArtwork(cover) } else { self?.showNoArtwork() }
                    return
                }
                guard attempt < 4, self?.isPlaying == true else { break }
                try? await Task.sleep(for: localCoverRetryDelay)
                guard !Task.isCancelled else { return }
            }
            self?.loadedArtworkKey = nil
            self?.showNoArtwork()
        }
    }

    private func showArtwork(_ data: Data) async {
        guard let image = NSImage(data: data) else { return showNoArtwork() }
        let palette = await Task.detached(priority: .utility) { AlbumColorPicker.palette(fromImageData: data) }.value
        guard !Task.isCancelled else { return }
        showArtwork(image, palette: palette)
    }

    private func showArtwork(_ image: NSImage, palette: WaveformPalette?) {
        artwork = image
        self.palette = palette ?? .fallback
    }

    /// Without a cover, the colours must not stay on the previous song's.
    private func showNoArtwork() {
        artwork = nil
        palette = .fallback
    }

    // MARK: - Scripts

    nonisolated static func refreshScript(for source: MusicSource) -> String {
        switch source {
        case .spotify:
            return """
            tell application id "\(source.bundleIdentifier)"
                if player state is stopped then return "stopped"
                set t to current track
                set sep to ASCII character 31
                return (player state as string) & sep & (id of t) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & (duration of t) & sep & (player position as string) & sep & (artwork url of t) & sep & (shuffling as string) & sep & (repeating as string)
            end tell
            """
        case .appleMusic:
            // Radio streams have no current track, so each read is wrapped in `try`.
            return """
            tell application id "\(source.bundleIdentifier)"
                if player state is stopped then return "stopped"
                set sep to ASCII character 31
                set pid to ""
                set trackName to ""
                set trackArtist to ""
                set trackAlbum to ""
                set trackDuration to 0
                set currentPosition to 0
                set shuffleState to "false"
                set repeatState to "off"
                try
                    set t to current track
                    set pid to persistent ID of t
                    set trackName to name of t
                    set trackArtist to artist of t
                    set trackAlbum to album of t
                    set trackDuration to duration of t
                end try
                try
                    set currentPosition to player position
                end try
                try
                    set shuffleState to (shuffle enabled as string)
                end try
                try
                    set repeatState to (song repeat as string)
                end try
                return (player state as string) & sep & pid & sep & trackName & sep & trackArtist & sep & trackAlbum & sep & (trackDuration as string) & sep & (currentPosition as string) & sep & shuffleState & sep & repeatState
            end tell
            """
        }
    }

    nonisolated static let appleMusicArtworkScript = """
    tell application id "\(MusicSource.appleMusic.bundleIdentifier)"
        try
            return raw data of artwork 1 of current track
        on error
            return ""
        end try
    end tell
    """

    // MARK: - Parsing

    /// Reads a player's playback notification. Anything but Playing/Stopped counts as paused.
    nonisolated static func parseNotification(_ info: [AnyHashable: Any], source: MusicSource) -> MusicNotificationUpdate {
        let stateText = info["Player State"] as? String ?? ""
        guard stateText != "Stopped" else {
            return MusicNotificationUpdate(state: .stopped, track: nil, positionSeconds: nil)
        }
        let state: MusicPlayerState = stateText == "Playing" ? .playing : .paused
        let title = info["Name"] as? String ?? ""
        let artist = info["Artist"] as? String ?? ""
        let album = info["Album"] as? String ?? ""

        switch source {
        case .spotify:
            let durationMs = (info["Duration"] as? NSNumber)?.doubleValue ?? 0
            let track = MusicTrack(
                id: info["Track ID"] as? String ?? "",
                title: title, artist: artist, album: album,
                durationSeconds: durationMs / 1000,
                source: .spotify
            )
            return MusicNotificationUpdate(
                state: state,
                track: track,
                positionSeconds: (info["Playback Position"] as? NSNumber)?.doubleValue
            )
        case .appleMusic:
            let durationMs = (info["Total Time"] as? NSNumber)?.doubleValue ?? 0
            let track = MusicTrack(
                id: appleMusicID(persistentID: info["PersistentID"], title: title, artist: artist, album: album),
                title: title, artist: artist, album: album,
                durationSeconds: durationMs / 1000,
                source: .appleMusic
            )
            return MusicNotificationUpdate(state: state, track: track, positionSeconds: nil)
        }
    }

    /// Turns the notification's number or AppleScript's hex string into the same
    /// `applemusic:<16 hex digits>` id. Streams without an ID fall back to their text.
    nonisolated static func appleMusicID(persistentID: Any?, title: String = "", artist: String = "", album: String = "") -> String {
        if let hex = normalizedPersistentID(persistentID) { return "applemusic:\(hex)" }
        return "applemusic:nopid:\(title)|\(artist)|\(album)"
    }

    /// 16-digit uppercase hex of a persistent ID. The notification sends a number that can be
    /// negative as a signed 64-bit value; AppleScript sends hex text (possibly short or lowercase).
    nonisolated static func normalizedPersistentID(_ raw: Any?) -> String? {
        let value: UInt64
        if let number = raw as? NSNumber {
            value = UInt64(bitPattern: number.int64Value)
        } else if let text = raw as? String {
            var hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if hex.lowercased().hasPrefix("0x") { hex = String(hex.dropFirst(2)) }
            guard !hex.isEmpty, hex.count <= 16, let parsed = UInt64(hex, radix: 16) else { return nil }
            value = parsed
        } else {
            return nil
        }
        let digits = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    /// Reads the output of `refreshScript(for:)`.
    nonisolated static func parseRefresh(_ output: String, source: MusicSource) -> MusicRefreshResult {
        guard output != "stopped" else { return .stopped }
        let fields = output.components(separatedBy: "\u{1F}")
        // osascript prints decimals with the user's separator.
        let number = { (text: String) in Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0 }

        switch source {
        case .spotify:
            guard fields.count >= 8 else { return .invalid }
            let track = MusicTrack(
                id: fields[1], title: fields[2], artist: fields[3], album: fields[4],
                durationSeconds: number(fields[5]) / 1000,
                // Local files have no link, which AppleScript prints as "missing value".
                artworkURL: URL(string: fields[7]).flatMap { $0.scheme == nil ? nil : $0 },
                source: .spotify
            )
            return .snapshot(MusicSnapshot(
                track: track,
                isPlaying: fields[0] == "playing",
                positionSeconds: number(fields[6]),
                isShuffling: fields.count >= 10 ? fields[8] == "true" : nil,
                isRepeating: fields.count >= 10 ? fields[9] == "true" : nil
            ))
        case .appleMusic:
            guard fields.count >= 9 else { return .invalid }
            if fields[0] == "stopped" { return .stopped }
            // No current track (e.g. some radio streams): nothing to show.
            guard !(fields[1].isEmpty && fields[2].isEmpty) else { return .invalid }
            let track = MusicTrack(
                id: appleMusicID(persistentID: fields[1], title: fields[2], artist: fields[3], album: fields[4]),
                title: fields[2], artist: fields[3], album: fields[4],
                durationSeconds: number(fields[5]),
                source: .appleMusic
            )
            return .snapshot(MusicSnapshot(
                track: track,
                isPlaying: fields[0] == "playing",
                positionSeconds: number(fields[6]),
                isShuffling: fields[7] == "true",
                isRepeating: fields[8] == "one" || fields[8] == "all"
            ))
        }
    }

    /// Decodes osascript's `«data XXXX<hex>»` (a four-character type, then hex bytes).
    nonisolated static func decodeAppleScriptData(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("«data "), trimmed.hasSuffix("»") else { return nil }
        let body = trimmed.dropFirst("«data ".count).dropLast()
        let hex = Array(body.dropFirst(4).utf8)
        guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        var data = Data(capacity: hex.count / 2)
        var index = 0
        while index < hex.count {
            guard let high = nibble(hex[index]), let low = nibble(hex[index + 1]) else { return nil }
            data.append(high << 4 | low)
            index += 2
        }
        return data
    }

    // MARK: - AppleScript

    /// Runs a script with osascript off the main thread so a permission prompt never freezes the UI.
    /// The first script waits for the answer to that prompt, so the timeout only catches a stuck osascript.
    nonisolated static func runAppleScript(_ source: String, timeout: TimeInterval = 150) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let data = runProcessWithTimeout(
                    executablePath: "/usr/bin/osascript", arguments: ["-e", source], commandTimeout: timeout
                ) else {
                    continuation.resume(returning: nil)
                    return
                }
                let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: text)
            }
        }
    }
}
