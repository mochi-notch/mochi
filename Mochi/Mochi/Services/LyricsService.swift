import Combine
import Foundation
import os

nonisolated private let logger = Logger(subsystem: "com.mktaher.mochi", category: "LyricsService")

nonisolated enum LyricsState: Equatable, Sendable {
    /// Lyrics are turned off in settings, or nothing is playing.
    case idle
    case loading
    case synced([LyricLine])
    /// Words without timestamps.
    case plain([String])
    case instrumental
    case unavailable

    /// Whether the player has words to show, so it gets the lyrics column and the expand button.
    var hasLyrics: Bool {
        switch self {
        case .synced, .plain: true
        default: false
        }
    }

    /// Settled with nothing to show: lyrics mode closes.
    var isSettledWithoutLyrics: Bool {
        switch self {
        case .idle, .instrumental, .unavailable: true
        case .loading, .synced, .plain: false
        }
    }
}

/// What LRCLIB said about a track. Cached on disk so a song is only looked up once.
nonisolated struct CachedLyrics: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case synced, plain, instrumental, missing
    }

    var kind: Kind
    var text: String?
    var fetchedAt: Date

    /// "Not found" is retried after a day, since LRCLIB is community-filled.
    static let missingRetryInterval: TimeInterval = 24 * 60 * 60

    func isFresh(at date: Date) -> Bool {
        kind != .missing || date.timeIntervalSince(fetchedAt) < Self.missingRetryInterval
    }

    var state: LyricsState {
        switch kind {
        case .synced:
            let lines = LRCParser.parse(text ?? "")
            return lines.isEmpty ? .unavailable : .synced(lines)
        case .plain:
            let lines = (text ?? "").components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return lines.contains { !$0.isEmpty } ? .plain(lines) : .unavailable
        case .instrumental:
            return .instrumental
        case .missing:
            return .unavailable
        }
    }
}

/// The track details LRCLIB matches on, copied off the main actor.
nonisolated struct LyricsQuery: Equatable, Sendable {
    var title: String
    var artist: String
    var album: String
    var durationSeconds: Double
}

@MainActor
extension LyricsQuery {
    init(track: MusicTrack) {
        self.init(title: track.title, artist: track.artist, album: track.album, durationSeconds: track.durationSeconds)
    }
}

/// One LRCLIB result.
nonisolated private struct LRCLIBRecord: Decodable {
    var duration: Double?
    var instrumental: Bool?
    var plainLyrics: String?
    var syncedLyrics: String?
}

nonisolated private enum LRCLIBResponse<Value> {
    case found(Value)
    case notFound
    case failed
}

/// Looks up synced lyrics for the Spotify track on lrclib.net (free, no account or key).
/// This and the album art are the only network requests for music; turning lyrics off stops it.
@MainActor
final class LyricsService: ObservableObject {
    static let shared = LyricsService()

    @Published private(set) var state: LyricsState = .idle {
        didSet {
            if state != .loading { previousTrackHadLyrics = state.hasLyrics }
        }
    }
    /// Lets the player keep its lyrics layout while the next song's lyrics load, instead of
    /// flashing the wide layout between two songs that both have words.
    private(set) var previousTrackHadLyrics = false

    private let music: MusicService
    private let session: URLSession
    private let cacheDirectory: URL
    private static let diskCacheLimit = 20 * 1024 * 1024
    private var memoryCache = BoundedCache<String, CachedLyrics>(capacity: 100)
    private var fetchTask: Task<Void, Never>?
    private var trackID: String?
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    init(
        music: MusicService = .shared,
        session: URLSession = .shared,
        cacheDirectory: URL = AppPaths.supportDirectory().appendingPathComponent("LyricsCache", isDirectory: true)
    ) {
        self.music = music
        self.session = session
        self.cacheDirectory = cacheDirectory
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: MochiPreferences.showLyricsKey) as? Bool ?? true
    }

    func start() {
        guard !started else { return }
        started = true
        music.$track
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                self?.load(for: track)
            }
            .store(in: &cancellables)
    }

    /// Called when the setting flips.
    func settingChanged() {
        trackID = nil
        load(for: music.track)
    }

    private func load(for track: MusicTrack?) {
        guard let track, Self.isEnabled, Self.canHaveLyrics(track) else {
            fetchTask?.cancel()
            trackID = nil
            state = .idle
            return
        }
        guard track.id != trackID else { return }
        trackID = track.id
        fetchTask?.cancel()

        let key = Self.cacheKey(for: track.id)
        if let cached = memoryCache[key] ?? readDisk(key: key), cached.isFresh(at: Date()) {
            memoryCache[key] = cached
            state = cached.state
            return
        }

        state = .loading
        let query = LyricsQuery(track: track)
        fetchTask = Task { [weak self, session] in
            let result = await Self.fetch(query, session: session)
            guard !Task.isCancelled, let self, self.trackID == track.id else { return }
            guard let result else {
                // A network failure is not cached, so the next play tries again.
                self.state = .unavailable
                return
            }
            self.memoryCache[key] = result
            self.writeDisk(result, key: key)
            self.state = result.state
        }
    }

    // MARK: - LRCLIB

    nonisolated static let baseURL = URL(string: "https://lrclib.net/api/")!

    /// Ads and podcast episodes have no lyrics; local files might.
    static func canHaveLyrics(_ track: MusicTrack) -> Bool {
        !track.title.isEmpty && !track.artist.isEmpty
            && !track.id.hasPrefix("spotify:ad:") && !track.id.hasPrefix("spotify:episode:")
    }

    nonisolated static func cacheKey(for trackID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let safe = String(trackID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return String(safe.suffix(120))
    }

    /// nil means the lookup failed (offline, server error) rather than "no lyrics".
    nonisolated static func fetch(_ track: LyricsQuery, session: URLSession) async -> CachedLyrics? {
        var exact = URLComponents(url: baseURL.appendingPathComponent("get"), resolvingAgainstBaseURL: false)!
        exact.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "album_name", value: track.album),
            URLQueryItem(name: "duration", value: String(Int(track.durationSeconds.rounded()))),
        ]
        switch await request(exact.url!, session: session, as: LRCLIBRecord.self) {
        case .found(let record):
            if let cached = cachedLyrics(from: record) { return cached }
        case .notFound:
            break
        case .failed:
            return nil
        }

        // The exact lookup needs the album and duration to match; search is looser.
        var search = URLComponents(url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        search.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        switch await request(search.url!, session: session, as: [LRCLIBRecord].self) {
        case .found(let records):
            let best = bestMatch(in: records, duration: track.durationSeconds)
            return best.flatMap(cachedLyrics(from:)) ?? CachedLyrics(kind: .missing, text: nil, fetchedAt: Date())
        case .notFound:
            return CachedLyrics(kind: .missing, text: nil, fetchedAt: Date())
        case .failed:
            return nil
        }
    }

    /// Prefers synced lyrics, then the closest duration, within a few seconds of the track.
    nonisolated private static func bestMatch(in records: [LRCLIBRecord], duration: Double) -> LRCLIBRecord? {
        let close = records.filter { record in
            guard let recordDuration = record.duration, duration > 0 else { return true }
            return abs(recordDuration - duration) <= 3
        }
        return close.min { lhs, rhs in
            let lhsSynced = lhs.syncedLyrics?.isEmpty == false
            let rhsSynced = rhs.syncedLyrics?.isEmpty == false
            if lhsSynced != rhsSynced { return lhsSynced }
            return abs((lhs.duration ?? duration) - duration) < abs((rhs.duration ?? duration) - duration)
        }
    }

    nonisolated private static func cachedLyrics(from record: LRCLIBRecord) -> CachedLyrics? {
        if record.instrumental == true {
            return CachedLyrics(kind: .instrumental, text: nil, fetchedAt: Date())
        }
        if let synced = record.syncedLyrics, !synced.isEmpty {
            return CachedLyrics(kind: .synced, text: synced, fetchedAt: Date())
        }
        if let plain = record.plainLyrics, !plain.isEmpty {
            return CachedLyrics(kind: .plain, text: plain, fetchedAt: Date())
        }
        return nil
    }

    nonisolated private static func request<Value: Decodable>(
        _ url: URL,
        session: URLSession,
        as type: Value.Type
    ) async -> LRCLIBResponse<Value> {
        var request = URLRequest(url: url, timeoutInterval: 10)
        // LRCLIB asks clients to name themselves.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        request.setValue("Mochi/\(version) (macOS notch app)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return .notFound }
            guard (200..<300).contains(status) else {
                logger.info("LRCLIB returned HTTP \(status)")
                return .failed
            }
            return .found(try JSONDecoder().decode(Value.self, from: data))
        } catch {
            if !(error is CancellationError) {
                logger.info("LRCLIB lookup failed: \(error.localizedDescription, privacy: .public)")
            }
            return .failed
        }
    }

    // MARK: - Disk cache

    private func fileURL(key: String) -> URL {
        cacheDirectory.appendingPathComponent(key).appendingPathExtension("json")
    }

    private func readDisk(key: String) -> CachedLyrics? {
        guard let data = try? Data(contentsOf: fileURL(key: key)) else { return nil }
        return try? JSONDecoder().decode(CachedLyrics.self, from: data)
    }

    /// Deletes the lyrics saved longest ago until the rest fit in `limit`.
    nonisolated static func pruneDiskCache(in directory: URL, toBytes limit: Int) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        let saved = files.filter { $0.pathExtension == "json" }.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, let date = values.contentModificationDate else { return nil }
            return (url, size, date)
        }
        var total = saved.reduce(0) { $0 + $1.size }
        for file in saved.sorted(by: { $0.date < $1.date }) where total > limit {
            guard (try? FileManager.default.removeItem(at: file.url)) != nil else { continue }
            total -= file.size
        }
    }

    private func writeDisk(_ cached: CachedLyrics, key: String) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(cached).write(to: fileURL(key: key), options: .atomic)
            Task.detached(priority: .utility) { [cacheDirectory] in
                Self.pruneDiskCache(in: cacheDirectory, toBytes: Self.diskCacheLimit)
            }
        } catch {
            logger.info("Couldn't cache lyrics: \(error.localizedDescription, privacy: .public)")
        }
    }
}
