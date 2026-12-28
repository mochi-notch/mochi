import AppKit
import AVFoundation
import Darwin

/// Finds the cover of a local file playing in Spotify. Spotify doesn't share covers for local
/// files, so this looks at which audio file Spotify has open and reads the cover from it.
nonisolated enum SpotifyLocalCover {
    enum Lookup: Equatable, Sendable {
        /// Spotify doesn't have this song's file open, e.g. because it is paused.
        case noFile
        /// The song's file, with its cover if it has one.
        case found(Data?)
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "m4p", "mp4", "aac", "wav"]

    static func isLocal(_ trackID: String) -> Bool { trackID.hasPrefix("spotify:local:") }

    static func lookup(_ track: MusicTrack) async -> Lookup {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: MusicSource.spotify.bundleIdentifier
        ).first else { return .noFile }
        return await lookup(track, in: openAudioFiles(of: app.processIdentifier))
    }

    /// Spotify can open the next song before this one ends, so the title has to match. The artist
    /// and album only choose between files with the same title.
    static func lookup(_ track: MusicTrack, in files: [URL]) async -> Lookup {
        var best: (score: Int, file: URL, cover: Data?)?
        for file in files {
            guard let tags = try? await AVURLAsset(url: file).load(.commonMetadata) else { continue }
            // Spotify shows the file name when a song has no title.
            let title = await text(.commonKeyTitle, in: tags) ?? file.deletingPathExtension().lastPathComponent
            guard matches(title, track.title) else { continue }
            var score = 0
            if matches(await text(.commonKeyArtist, in: tags), track.artist) { score += 1 }
            if matches(await text(.commonKeyAlbumName, in: tags), track.album) { score += 1 }
            guard score > best?.score ?? -1 else { continue }
            let artwork = AVMetadataItem.metadataItems(from: tags, filteredByIdentifier: .commonIdentifierArtwork).first
            best = (score, file, try? await artwork?.load(.dataValue))
        }
        guard let best else { return .noFile }
        return .found(best.cover ?? folderCover(nextTo: best.file))
    }

    /// The audio files a process has open.
    static func openAudioFiles(of pid: pid_t) -> [URL] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Leave room for files opened between the two calls.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard used > 0 else { return [] }

        var files: [URL] = []
        for descriptor in descriptors.prefix(Int(used) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else { continue }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let file = URL(fileURLWithPath: path)
            if audioExtensions.contains(file.pathExtension.lowercased()), !files.contains(file) { files.append(file) }
        }
        return files
    }

    /// The album cover many music folders keep beside the songs.
    private static func folderCover(nextTo file: URL) -> Data? {
        let folder = file.deletingLastPathComponent()
        for name in ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.jpeg", "folder.png"] {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)) { return data }
        }
        return nil
    }

    private static func text(_ key: AVMetadataKey, in tags: [AVMetadataItem]) async -> String? {
        let item = AVMetadataItem.metadataItems(from: tags, withKey: key, keySpace: .common).first
        guard let value = try? await item?.load(.stringValue), !value.isEmpty else { return nil }
        return value
    }

    private static func matches(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return trim(a).compare(trim(b), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}
