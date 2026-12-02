import CoreGraphics
import Foundation

/// Decides when Mochi should not drop the panel down on its own: while the screen is being
/// shared or recorded, or a Focus is on. Evaluated on demand, never polled.
@MainActor
enum QuietModeDetector {
    /// True when Mochi should not drop the panel down on its own. False when the setting is off.
    static func shouldStayQuiet(defaults: UserDefaults = .standard) -> Bool {
        guard MochiPreferences.bool(MochiPreferences.quietModeKey, in: defaults) else { return false }
        return isScreenShared() || isFocusActive()
    }

    nonisolated static func isScreenShared() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsShared"] as? Bool == true
    }

    nonisolated static var defaultAssertionsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
    }

    /// Reads the Focus assertions file. macOS needs Full Disk Access for it; on any failure this is simply false.
    nonisolated static func isFocusActive(assertionsURL: URL = QuietModeDetector.defaultAssertionsURL) -> Bool {
        guard let data = try? Data(contentsOf: assertionsURL) else { return false }
        return focusIsActive(inAssertionsJSON: data)
    }

    /// Active when any element of the top-level `data` array has a non-empty `storeAssertionRecords`.
    nonisolated static func focusIsActive(inAssertionsJSON data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else { return false }
        return entries.contains { entry in
            guard let records = entry["storeAssertionRecords"] as? [Any] else { return false }
            return !records.isEmpty
        }
    }
}
