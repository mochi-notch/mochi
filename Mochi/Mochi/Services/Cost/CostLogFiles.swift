import Foundation

/// A log as it stood when a scan listed it.
nonisolated struct CostLogFile {
    let url: URL
    let size: Int64
    let mtime: Double
    var identity: Identity? = nil

    /// Leaves out the device, whose number can change when the Mac restarts.
    struct Identity: Codable, Hashable {
        let inode: UInt64
        let creationSeconds: Int
        let creationNanoseconds: Int

        init(_ info: stat) {
            inode = info.st_ino
            creationSeconds = info.st_birthtimespec.tv_sec
            creationNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    struct Checkpoint: Codable, Equatable {
        let head: UInt64
        let tail: UInt64
    }

    static func modificationTime(_ info: stat) -> Double {
        Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
    }
}

nonisolated enum CostLogFiles {
    static func canonicalRoot(_ root: URL) -> URL {
        root.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Every physical log under the roots, stat'ed once.
    static func list(in roots: [URL]) -> [CostLogFile] {
        var files: [CostLogFile] = []
        var listedRoots = Set<String>()
        var listedFiles = Set<[UInt64]>()
        for directory in roots {
            let root = canonicalRoot(directory)
            guard listedRoots.insert(root.path).inserted,
                  let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [])
            else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                var info = stat()
                // The enumerator does not traverse directory symlinks. A symlink to a log can still
                // be encountered, so follow it and deduplicate the resulting file identity.
                guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                guard listedFiles.insert([UInt64(bitPattern: Int64(info.st_dev)), info.st_ino]).inserted
                else { continue }
                files.append(CostLogFile(url: url, size: info.st_size,
                                         mtime: CostLogFile.modificationTime(info),
                                         identity: CostLogFile.Identity(info)))
            }
        }
        return files
    }

    enum ReadError: Error {
        case unavailable
        case rewritten
    }

    /// Delivers the complete lines up to the listed size, a piece of the log at a time: some logs are
    /// hundreds of megabytes. A live log can grow meanwhile; the rest is left for the next scan.
    /// Lines delivered before an error must be dropped with whatever was made of them.
    static func forEachLine(in log: CostLogFile, from offset: Int64,
                            matching previous: CostLogFile.Checkpoint? = nil, pieceSize: Int = 1 << 20,
                            _ body: (UnsafeRawBufferPointer) -> Void) throws -> (Int64, CostLogFile.Checkpoint?) {
        guard (0...log.size).contains(offset) else { throw ReadError.rewritten }
        let handle = try FileHandle(forReadingFrom: log.url)
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        func holdsListedLog() -> Bool {
            var info = stat()
            return fstat(fd, &info) == 0 && info.st_size >= log.size
                && log.identity == CostLogFile.Identity(info)
        }
        guard holdsListedLog() else { throw ReadError.unavailable }
        if let previous {
            let current = try checkpoint(fd, at: offset)
            guard previous == current else { throw ReadError.rewritten }
        }
        var buffer = [UInt8](repeating: 0, count: Int(min(Int64(pieceSize), log.size - offset)))
        var position = offset
        // Bytes at the start of the buffer that belong to a line whose end hasn't been read.
        var held = 0
        while position < log.size {
            if held == buffer.count { buffer.append(contentsOf: repeatElement(0, count: held)) }
            let wanted = min(buffer.count - held, Int(log.size - position))
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + held, wanted, position) }
            guard count > 0 else { throw ReadError.unavailable }
            position += Int64(count)
            // Parsing leaves autoreleased objects behind, which would otherwise pile up until the whole scan ends.
            held = autoreleasepool {
                buffer.withUnsafeMutableBytes { bytes in
                    let base = bytes.baseAddress!
                    let filled = held + count
                    var start = 0
                    var searched = held
                    while let newline = memchr(base + searched, 0x0A, filled - searched) {
                        let lineEnd = base.distance(to: newline)
                        body(UnsafeRawBufferPointer(rebasing: bytes[start..<lineEnd]))
                        start = lineEnd + 1
                        searched = start
                    }
                    memmove(base, base + start, filled - start)
                    return filled - start
                }
            }
        }
        let consumed = log.size - Int64(held)
        let next = consumed == 0 ? nil : try checkpoint(fd, at: consumed)
        guard holdsListedLog() else { throw ReadError.unavailable }
        return (consumed, next)
    }

    // Verify both ends of the consumed prefix on growth without rereading the old log.
    private static func checkpoint(_ fd: Int32, at offset: Int64) throws -> CostLogFile.Checkpoint {
        let count = Int(min(256, offset))
        func readHash(at start: Int64) throws -> UInt64 {
            try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { buffer in
                guard pread(fd, buffer.baseAddress, count, start) == count else { throw ReadError.unavailable }
                return hash(buffer)
            }
        }
        let head = try readHash(at: 0)
        let tail = offset <= count ? head : try readHash(at: offset - Int64(count))
        return CostLogFile.Checkpoint(head: head, tail: tail)
    }

    private static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }
}

extension CostUsageCache {
    /// Keeps archive moves and aliases on the original offset, and remembers temporarily absent logs.
    nonisolated private mutating func track(_ logs: [CostLogFile], windowStart: Date) {
        let paths = Set(logs.map(\.url.path))
        let missing = files.keys.filter { !paths.contains($0) }
        guard !missing.isEmpty else { return }
        var movedFrom: [CostLogFile.Identity: String] = [:]
        // States from caches without identities can only be matched to a moved log by its name.
        var unidentified: [String: [String]] = [:]
        for path in missing {
            if let identity = files[path]?.logIdentity {
                movedFrom[identity] = path
            } else {
                let url = URL(fileURLWithPath: path)
                let resolved = CostLogFiles.canonicalRoot(url).path
                if paths.contains(resolved), files[resolved] == nil {
                    files[resolved] = files.removeValue(forKey: path)
                } else {
                    unidentified[url.lastPathComponent, default: []].append(path)
                }
            }
        }
        for log in logs where files[log.url.path] == nil {
            let name = log.url.lastPathComponent
            if let identity = log.identity, let oldPath = movedFrom.removeValue(forKey: identity) {
                files[log.url.path] = files.removeValue(forKey: oldPath)
            } else if let oldPaths = unidentified[name], oldPaths.count == 1 {
                unidentified[name] = nil
                files[log.url.path] = files.removeValue(forKey: oldPaths[0])
            }
        }

        let cutoff = windowStart.timeIntervalSince1970
        for path in missing {
            if let state = files[path], state.mtime < cutoff {
                files[path] = nil
            }
        }
    }

    /// On replacement the present logs must be reparsed together for cross-file deduplication.
    /// Missing logs keep their state, so one that comes back isn't counted again.
    nonisolated private mutating func prepareToRebuildLogs(_ logs: [CostLogFile]) {
        let paths = Set(logs.map(\.url.path))
        files = files.filter { !paths.contains($0.key) }
        buckets = DailyCostReport.merged(files.values.compactMap(\.logBuckets))
    }

    nonisolated mutating func scanLogs(
        _ logs: [CostLogFile], windowStart: Date, sinceKey: String,
        parse: (CostLogFile, inout FileState, inout DayModelBuckets) throws -> Void,
        resetParser: () -> Void
    ) {
        track(logs, windowStart: windowStart)
        let original = self
        // Counted by a version that didn't keep each log's share.
        func lacksKnownSpend(_ log: CostLogFile) -> Bool {
            original.files[log.url.path].map { $0.offset > 0 && $0.logBuckets == nil } ?? false
        }
        var logs = logs
        var rebuilding = false
        var recountedSpend: [DayModelBuckets] = []
        while true {
            do {
                for log in logs {
                    let path = log.url.path
                    let tracked = files[path]
                    var state = tracked ?? FileState(size: 0, mtime: 0, offset: 0)
                    let sameTime = state.mtime == log.mtime
                        || (state.logIdentity == nil && abs(state.mtime - log.mtime) < 0.000_001)
                    let sameMetadata = state.size == log.size && sameTime
                    if sameMetadata, state.logIdentity == log.identity { continue }
                    if state.offset > 0 {
                        // Without an identity, from an older cache, only a shorter log is surely rewritten.
                        let isReplaced = state.logIdentity != nil
                            && (state.logIdentity != log.identity || (log.size == state.size && !sameMetadata))
                        if log.size < state.size || isReplaced { throw CostLogFiles.ReadError.rewritten }
                    }

                    var additions: DayModelBuckets = [:]
                    // An older cache's log last changed before the window was skipped and still can be.
                    let isStillUnread = sameMetadata && state.logIdentity == nil && state.offset == 0
                    if !isStillUnread, tracked != nil || log.mtime >= windowStart.timeIntervalSince1970
                        || (rebuilding && original.files[path]?.offset ?? 0 > 0) {
                        let hasKnownSpend = state.offset == 0 || state.logBuckets != nil
                        do {
                            try parse(log, &state, &additions)
                        } catch CostLogFiles.ReadError.rewritten {
                            throw CostLogFiles.ReadError.rewritten
                        } catch {
                            if rebuilding, original.files[path]?.offset ?? 0 > 0 {
                                self = original
                                return
                            }
                            continue
                        }
                        // A copy of a counted log, as in a duplicated Codex home, repeats its lines.
                        if !rebuilding, tracked == nil, !additions.isEmpty, logs.contains(where: {
                            $0.url.lastPathComponent == log.url.lastPathComponent
                                && original.files[$0.url.path]?.offset ?? 0 > 0
                        }) {
                            throw CostLogFiles.ReadError.rewritten
                        }
                        if rebuilding, lacksKnownSpend(log) { recountedSpend.append(additions) }
                        if hasKnownSpend {
                            state.logBuckets = DailyCostReport.merged([state.logBuckets ?? [:], additions])
                                .filter { $0.key >= sinceKey }
                        }
                        for (day, models) in additions {
                            for (model, totals) in models {
                                buckets[day, default: [:]][model, default: ModelTokenTotals()] += totals
                            }
                        }
                    }
                    state.size = log.size
                    state.mtime = log.mtime
                    state.logIdentity = log.identity
                    files[path] = state
                }
                if rebuilding {
                    // Older caches never said which log their spend came from. What the logs still here
                    // don't account for belongs to deleted ones, so it stays.
                    let known = original.files.values.compactMap(\.logBuckets)
                    let deleted = DailyCostReport.remainder(of: original.buckets, minus: known + recountedSpend)
                    buckets = DailyCostReport.merged([buckets, deleted])
                }
                buckets = buckets.filter { $0.key >= sinceKey }
                return
            } catch {
                self = original
                if rebuilding { return }
                prepareToRebuildLogs(logs)
                // First, so lines they share with other logs count as theirs, as they may have before.
                logs = logs.filter(lacksKnownSpend) + logs.filter { !lacksKnownSpend($0) }
                rebuilding = true
                resetParser()
            }
        }
    }
}

/// A byte string to find in log lines. Lines run to kilobytes and most lack the marker, so a
/// Boyer–Moore–Horspool search that skips ahead beats libc's memmem several times over.
nonisolated struct LogLineMarker: Sendable {
    let bytes: [UInt8]
    private let skip: [Int]

    init(_ text: String) {
        bytes = Array(text.utf8)
        var skip = [Int](repeating: bytes.count, count: Int(UInt8.max) + 1)
        for (index, byte) in bytes.dropLast().enumerated() {
            skip[Int(byte)] = bytes.count - 1 - index
        }
        self.skip = skip
    }

    func occurs(in line: UnsafeRawBufferPointer) -> Bool {
        offset(in: line, from: 0) != nil
    }

    func offset(in line: UnsafeRawBufferPointer, from start: Int) -> Int? {
        guard let base = line.baseAddress else { return nil }
        return bytes.withUnsafeBufferPointer { needle in
            guard let needleBase = needle.baseAddress else { return nil }
            return skip.withUnsafeBufferPointer { skip in
                let last = needle.count - 1
                var candidate = start
                while candidate + last < line.count {
                    let tail = line[candidate + last]
                    if tail == needle[last], memcmp(base + candidate, needleBase, last) == 0 {
                        return candidate
                    }
                    candidate += skip[Int(tail)]
                }
                return nil
            }
        }
    }
}

nonisolated enum CostLogLine {
    // A timestamp written with a UTC offset (-12:00 to +14:00) can name a day up to two days off the local one.
    static let timeZoneSlackDays = 2

    private static let fractionalTimestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondTimestamp = Date.ISO8601FormatStyle()
    private static let timestampKey = LogLineMarker(#""timestamp""#)
    private static let valueStart = Array(#":""#.utf8)
    private static let dayLength = "yyyy-MM-dd".count

    /// The day a line's timestamp must reach to possibly fall in a window starting at `windowStart`.
    /// Timestamps name Gregorian days, whatever calendar the window is counted in.
    static func cutoffDay(forWindowStart windowStart: Date, timeZone: TimeZone) -> [UInt8] {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let cutoff = gregorian.date(byAdding: .day, value: -timeZoneSlackDays, to: windowStart) ?? windowStart
        return Array(DailyCostReport.dayKey(cutoff, calendar: gregorian).utf8)
    }

    /// ISO8601DateFormatter goes through ICU on every call, which made it the slowest step of a scan.
    static func date(fromTimestamp text: String) -> Date? {
        (try? fractionalTimestamp.parse(text)) ?? (try? wholeSecondTimestamp.parse(text))
    }

    /// True when the line has a timestamp and every one is dated before `cutoffDay`, so parsing it can be skipped.
    /// Every one is checked because tool input nested in the line can carry its own.
    static func isDated(_ line: UnsafeRawBufferPointer, before cutoffDay: [UInt8]) -> Bool {
        var searchStart = 0
        var foundTimestamp = false
        while let key = timestampKey.offset(in: line, from: searchStart) {
            let valueOffset = key + timestampKey.bytes.count
            let dayStart = valueOffset + valueStart.count
            let dayEnd = dayStart + dayLength
            guard dayEnd <= line.count,
                  line[valueOffset..<dayStart].elementsEqual(valueStart),
                  line[dayStart..<dayEnd].lexicographicallyPrecedes(cutoffDay) else { return false }
            foundTimestamp = true
            searchStart = dayEnd
        }
        return foundTimestamp
    }
}
