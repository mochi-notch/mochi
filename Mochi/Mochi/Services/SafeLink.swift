import AppKit
import SwiftUI

/// Decides what a link in an agent's text may do. That text can be steered by whatever the agent read,
/// so a click never launches a file, mounts a server or runs another app's URL scheme.
nonisolated enum SafeLink {
    enum Action: Equatable {
        case open(URL)
        /// Shown in Finder, so the user sees what it is before opening it.
        case reveal(URL)
        case block
    }

    static func action(
        for url: URL, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Action {
        if let file = localFile(url) { return .reveal(withoutLineNumber(file, fileExists: fileExists)) }
        switch url.scheme?.lowercased() {
        case "http", "https": return .open(url)
        default: return .block
        }
    }

    /// The file on this Mac a link points at: a `file:` URL, or a bare absolute path as agents write them.
    static func localFile(_ url: URL) -> URL? {
        let isThisMac = url.host.map { $0.isEmpty || $0.lowercased() == "localhost" } ?? true
        guard isThisMac else { return nil }
        if url.isFileURL { return url }
        guard url.scheme == nil, url.path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: url.path)
    }

    /// Agents link to lines as "file.swift:42" or "file.swift#L42", which Finder can't find.
    private static func withoutLineNumber(_ file: URL, fileExists: (String) -> Bool) -> URL {
        let path = file.path
        if !fileExists(path), let line = path.range(of: #":\d+([:-]\d+)*$"#, options: .regularExpression) {
            return URL(fileURLWithPath: String(path[..<line.lowerBound]))
        }
        return file.fragment == nil ? file : URL(fileURLWithPath: path)
    }

    @MainActor
    static func perform(_ url: URL) {
        switch action(for: url) {
        case .open(let url): NSWorkspace.shared.open(url)
        case .reveal(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .block: break
        }
    }
}

extension View {
    /// Sends clicks on links in this view through `SafeLink`.
    func opensLinksSafely() -> some View {
        environment(\.openURL, OpenURLAction { url in
            SafeLink.perform(url)
            return .handled
        })
    }
}
