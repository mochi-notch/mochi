import AppKit
import Combine
import CoreImage
import SwiftUI
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "SpotifyService")

struct SpotifyTrack: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var durationSeconds: Double
    var artworkURL: URL?
}

/// Talks to the Spotify desktop app on this Mac. No Spotify account, API key or
/// web API: track changes come from the notification Spotify posts locally, and
/// controls go through AppleScript (macOS asks once to allow controlling Spotify).
/// Its only network request is downloading the album art from Spotify's image CDN
/// (lyrics are looked up separately by LyricsService).
@MainActor
final class SpotifyService: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    nonisolated static let integrationEnabledKey = "spotifyIntegrationEnabled"
    static var integrationEnabled: Bool {
        UserDefaults.standard.object(forKey: integrationEnabledKey) as? Bool ?? true
    }
    static let shared = SpotifyService()
    nonisolated static let bundleIdentifier = "com.spotify.client"
    nonisolated static let playbackNotification = Notification.Name("com.spotify.client.PlaybackStateChanged")

    @Published private(set) var track: SpotifyTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var isShuffling = false
    @Published private(set) var isRepeating = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var positionSeconds: Double = 0
    /// Soft colours from the album art for the waveform and player accents.
    @Published private(set) var palette: WaveformPalette = .fallback
    @Published private(set) var isShowingTrackChange = false
    private var trackChangeTask: Task<Void, Never>?
    private var positionUpdatedAt = Date()
    private var playbackRevision: UInt64 = 0
    private var refreshGeneration: UInt64 = 0

    private let isRunning: @MainActor () -> Bool
    private let executeScript: @Sendable (String) async -> String?

    init(
        isRunning: @escaping @MainActor () -> Bool = { SpotifyService.isSpotifyRunning },
        executeScript: @escaping @Sendable (String) async -> String? = { await SpotifyService.runAppleScript($0) }
    ) {
        self.isRunning = isRunning
        self.executeScript = executeScript
    }

    /// Metadata/artwork refreshes and pause/resume do not retrigger the reveal.
    func updateTrack(_ newTrack: SpotifyTrack, playing: Bool) {
        playbackRevision &+= 1
        let changed = track?.id != newTrack.id
        let shouldReveal = track != nil && changed && playing
        if changed {
            artworkTask?.cancel()
            artwork = nil
            loadedArtworkURL = nil
        }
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

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var artworkTask: Task<Void, Never>?
    private var loadedArtworkURL: URL?
    private var started = false

    static var isSpotifyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    func start() {
        guard Self.integrationEnabled, !started else { return }
        started = true

        let distributed = DistributedNotificationCenter.default()
        let token = distributed.addObserver(forName: Self.playbackNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self?.apply(notificationInfo: info) }
        }
        observers.append((distributed, token))

        let workspace = NSWorkspace.shared.notificationCenter
        let quitToken = workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == SpotifyService.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.clear() }
        }
        observers.append((workspace, quitToken))

        if isRunning() {
            Task { await refresh() }
        }
    }

    func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        started = false
        clear()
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
        send("set shuffling to \(isShuffling)")
    }

    func toggleRepeat() {
        isRepeating.toggle()
        send("set repeating to \(isRepeating)")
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

    func openSpotify() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func send(_ command: String) {
        // Never launch Spotify just to send it a command.
        guard isRunning() else { return }
        Task {
            _ = await executeScript("tell application id \"\(Self.bundleIdentifier)\" to \(command)")
            await refresh()
        }
    }

    // MARK: - State

    private func apply(notificationInfo info: [AnyHashable: Any]) {
        let state = info["Player State"] as? String ?? ""
        guard state != "Stopped" else {
            clear()
            return
        }

        let id = info["Track ID"] as? String ?? ""
        let durationMs = (info["Duration"] as? NSNumber)?.doubleValue ?? 0
        let newTrack = SpotifyTrack(
            id: id,
            title: info["Name"] as? String ?? "",
            artist: info["Artist"] as? String ?? "",
            album: info["Album"] as? String ?? "",
            durationSeconds: durationMs / 1000,
            artworkURL: track?.id == id ? track?.artworkURL : nil
        )
        let trackChanged = newTrack.id != track?.id
        let position = (info["Playback Position"] as? NSNumber)?.doubleValue
            ?? (trackChanged ? 0 : currentPosition(at: Date()))
        updateTrack(newTrack, playing: state == "Playing")
        setPosition(position)

        // The notification has no artwork, so ask the app for it.
        if trackChanged || newTrack.artworkURL == nil {
            Task { await refresh() }
        }
    }

    /// Reads the full current state from Spotify, including the artwork URL.
    func refresh() async {
        guard Self.integrationEnabled else { return }
        refreshGeneration &+= 1
        let requestGeneration = refreshGeneration
        let requestRevision = playbackRevision
        guard isRunning() else {
            clear()
            return
        }
        let script = """
        tell application id "\(Self.bundleIdentifier)"
            if player state is stopped then return "stopped"
            set t to current track
            set sep to ASCII character 31
            return (player state as string) & sep & (id of t) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & (duration of t) & sep & (player position as string) & sep & (artwork url of t) & sep & (shuffling as string) & sep & (repeating as string)
        end tell
        """
        guard let output = await executeScript(script),
              requestGeneration == refreshGeneration,
              requestRevision == playbackRevision else { return }
        guard output != "stopped" else {
            clear()
            return
        }
        let fields = output.components(separatedBy: "\u{1F}")
        guard fields.count >= 8 else { return }

        let number = { (text: String) in Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        let newTrack = SpotifyTrack(
            id: fields[1],
            title: fields[2],
            artist: fields[3],
            album: fields[4],
            durationSeconds: number(fields[5]) / 1000,
            artworkURL: URL(string: fields[7])
        )
        updateTrack(newTrack, playing: fields[0] == "playing")
        if fields.count >= 10 {
            isShuffling = fields[8] == "true"
            isRepeating = fields[9] == "true"
        }
        setPosition(number(fields[6]))
        loadArtwork(from: newTrack.artworkURL)
    }

    private func setPosition(_ seconds: Double) {
        positionSeconds = seconds
        positionUpdatedAt = Date()
    }

    private func clear() {
        playbackRevision &+= 1
        refreshGeneration &+= 1
        trackChangeTask?.cancel()
        isShowingTrackChange = false
        track = nil
        isPlaying = false
        artwork = nil
        palette = .fallback
        loadedArtworkURL = nil
        artworkTask?.cancel()
        setPosition(0)
    }

    private func loadArtwork(from url: URL?) {
        guard let url, url != loadedArtworkURL else { return }
        loadedArtworkURL = url
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled, let image = NSImage(data: data) else { return }
                let palette = await Task.detached(priority: .utility) { Self.palette(fromImageData: data) }.value
                guard !Task.isCancelled else { return }
                self?.artwork = image
                self?.palette = palette ?? .fallback
            } catch {
                logger.debug("Artwork download failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Palette

    /// Averages the left and right thirds of the cover, then softens both into pastels
    /// so the waveform stays gentle against the black notch.
    nonisolated static func palette(fromImageData data: Data) -> WaveformPalette? {
        guard let image = CIImage(data: data) else { return nil }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let extent = image.extent
        let third = extent.width / 3

        func average(_ rect: CGRect) -> NSColor? {
            guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(CIVector(cgRect: rect), forKey: kCIInputExtentKey)
            guard let output = filter.outputImage else { return nil }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(
                output,
                toBitmap: &pixel,
                rowBytes: 4,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBA8,
                colorSpace: nil
            )
            return NSColor(
                deviceRed: CGFloat(pixel[0]) / 255,
                green: CGFloat(pixel[1]) / 255,
                blue: CGFloat(pixel[2]) / 255,
                alpha: 1
            )
        }

        guard
            let left = average(CGRect(x: extent.minX, y: extent.minY, width: third, height: extent.height)),
            let right = average(CGRect(x: extent.maxX - third, y: extent.minY, width: third, height: extent.height))
        else { return nil }

        func pastel(_ color: NSColor, hueShift: CGFloat) -> Color {
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            // Near-grey covers get a gentle tint instead of a flat grey.
            let s = saturation < 0.12 ? 0.25 : min(max(saturation, 0.35), 0.55)
            let h = (hue + hueShift).truncatingRemainder(dividingBy: 1)
            return Color(hue: Double(h), saturation: Double(s), brightness: 0.95)
        }

        let start = pastel(left, hueShift: 0)
        // Keep the two ends apart so the gradient reads even on one-colour covers.
        let leftHue = left.hueComponent, rightHue = right.hueComponent
        let hueDistance = abs(leftHue - rightHue)
        let end = pastel(right, hueShift: hueDistance < 0.08 ? 0.12 : 0)
        return WaveformPalette(start: start, end: end)
    }

    // MARK: - AppleScript

    /// Runs a script with osascript off the main thread so a permission prompt never freezes the UI.
    nonisolated static func runAppleScript(_ source: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = Pipe()
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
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
