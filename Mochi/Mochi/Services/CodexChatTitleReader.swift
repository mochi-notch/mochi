import Foundation

/// Codex's append-only name index reflects generated titles and sidebar renames.
/// The state database's `title` can remain the original prompt instead.
nonisolated enum CodexChatTitleReader {
    private struct Entry: Decodable {
        let id: String
        let thread_name: String
    }

    static func titles(at url: URL, matching threadIDs: Set<String>) -> [String: String] {
        guard !threadIDs.isEmpty, let data = try? Data(contentsOf: url) else { return [:] }
        return titles(in: data, matching: threadIDs)
    }

    static func titles(in data: Data, matching threadIDs: Set<String>) -> [String: String] {
        let decoder = JSONDecoder()
        var titles: [String: String] = [:]
        for line in data.split(separator: 0x0A) {
            guard let entry = try? decoder.decode(Entry.self, from: Data(line)),
                  threadIDs.contains(entry.id) else { continue }
            let name = entry.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
            // Ignore incomplete writes and blank names; the last valid rename wins.
            if !name.isEmpty { titles[entry.id] = name }
        }
        return titles
    }
}
