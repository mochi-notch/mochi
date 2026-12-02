import Foundation

/// Where Mochi keeps its files: ~/Library/Application Support/Mochi.
nonisolated enum AppPaths {
    static let supportFolderName = "Mochi"
    /// Relative to the home folder, for shell scripts and hook commands.
    static let supportRelativePath = "Library/Application Support/\(supportFolderName)"

    static func supportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(supportRelativePath, isDirectory: true)
    }
}
