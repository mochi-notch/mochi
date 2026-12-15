import Foundation

nonisolated enum AppVersion {
    static func display(in info: [String: Any]) -> String {
        info["CFBundleShortVersionString"] as? String ?? "Unknown"
    }
}
