import Foundation

/// One timed line of synced lyrics. An empty `text` is an instrumental break.
nonisolated struct LyricLine: Equatable, Hashable, Sendable, Identifiable {
    let id: Int
    let time: Double
    let text: String

    var isBreak: Bool { text.isEmpty }
}

/// Parses LRC text (`[mm:ss.xx] words`) into time-ordered lines. Pure, so it can be unit tested.
nonisolated enum LRCParser {
    /// A gap this long between two sung lines gets a ♪ break, so the highlight doesn't sit on a
    /// finished line through a long solo.
    static let longGap: Double = 12
    /// How long after a line the inserted break starts.
    static let breakDelay: Double = 6
    /// Songs that start later than this open on a ♪ line instead of nothing highlighted.
    static let introGap: Double = 2

    static func parse(_ text: String) -> [LyricLine] {
        var offset: Double = 0
        var timed: [(time: Double, text: String)] = []

        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var stamps: [Double] = []

            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if let seconds = timestamp(tag) {
                    stamps.append(seconds)
                } else if tag.lowercased().hasPrefix("offset:"),
                          let milliseconds = Double(tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)) {
                    // A positive offset makes the lyrics come earlier.
                    offset = milliseconds / 1000
                } else {
                    // [ar:], [ti:] and other metadata tags: nothing to show.
                    break
                }
            }

            guard !stamps.isEmpty else { continue }
            let words = stripWordTimings(String(rest)).trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                timed.append((stamp, words))
            }
        }

        // Stable order for lines that share a timestamp.
        let sorted = timed.enumerated()
            .sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map { (time: max(0, $0.element.time - offset), text: $0.element.text) }

        return withBreaks(sorted)
    }

    /// The line being sung at `time`, or nil before the first line.
    static func index(at time: Double, in lines: [LyricLine]) -> Int? {
        guard let first = lines.first, time >= first.time else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= time {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    // MARK: - Private

    /// `mm:ss`, `mm:ss.xx` or `mm:ss:xx`.
    private static func timestamp(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let minutes = Int(parts[0]), minutes >= 0 else { return nil }
        let secondsText = parts.count == 3 ? "\(parts[1]).\(parts[2])" : String(parts[1])
        guard let seconds = Double(secondsText), seconds >= 0, seconds < 60,
              secondsText.first?.isNumber == true else { return nil }
        return Double(minutes) * 60 + seconds
    }

    /// Enhanced LRC puts `<mm:ss.xx>` before each word; the view only highlights whole lines.
    private static func stripWordTimings(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var result = ""
        var inTag = false
        for character in text {
            if character == "<" {
                inTag = true
            } else if character == ">" && inTag {
                inTag = false
            } else if !inTag {
                result.append(character)
            }
        }
        return result.replacingOccurrences(of: "  ", with: " ")
    }

    private static func withBreaks(_ lines: [(time: Double, text: String)]) -> [LyricLine] {
        var result: [(time: Double, text: String)] = []
        if let first = lines.first, first.time > introGap, !first.text.isEmpty {
            result.append((0, ""))
        }
        for (index, line) in lines.enumerated() {
            // Two breaks in a row show as one.
            if line.text.isEmpty, result.last?.text.isEmpty == true { continue }
            result.append(line)
            if !line.text.isEmpty, index + 1 < lines.count {
                let next = lines[index + 1]
                if !next.text.isEmpty, next.time - line.time > longGap {
                    result.append((line.time + breakDelay, ""))
                }
            }
        }
        // A trailing break after the last line just blanks the end of the song.
        while result.count > 1, result.last?.text.isEmpty == true {
            result.removeLast()
        }
        if result.count == 1, result[0].text.isEmpty { return [] }
        return result.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
    }
}
