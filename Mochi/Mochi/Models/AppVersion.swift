import Foundation

nonisolated enum AppVersion {
    static func releaseTag(in info: [String: Any]) -> String? {
        guard let tag = info["MochiReleaseTag"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let parsed = MochiRelease.version(tag), let base = MochiRelease.version(version),
              parsed.prefix(3) == base.prefix(3) else { return nil }
        return tag
    }

    static func display(in info: [String: Any]) -> String {
        if let tag = releaseTag(in: info) { return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
        return info["CFBundleShortVersionString"] as? String ?? "Unknown"
    }
}
