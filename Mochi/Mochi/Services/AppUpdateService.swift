import Foundation
import CryptoKit
import AppKit

nonisolated struct MochiRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let id: Int?
        let name: String
        let browser_download_url: URL
    }
    let tag_name: String
    let body: String?
    let prerelease: Bool
    let draft: Bool
    let html_url: URL
    let assets: [Asset]

    func archive(architecture: String) -> Asset? {
        assets.first { $0.name == "Mochi-\(tag_name)-\(architecture).zip" }
            ?? assets.first { $0.name == "Mochi-\(tag_name)-universal.zip" }
    }

    static func version(_ tag: String) -> [Int]? {
        let raw = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = raw.components(separatedBy: ".")
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init) == parts else { return nil }
        return numbers
    }

    static func newest(_ releases: [Self]) -> Self? {
        releases.filter { !$0.draft && !$0.prerelease && $0.tag_name.hasPrefix("v") && version($0.tag_name) != nil }
            .max { version($0.tag_name)!.lexicographicallyPrecedes(version($1.tag_name)!) }
    }
}

@MainActor @Observable
final class AppUpdateService {
    struct Transport {
        var data: (URLRequest) async throws -> (Data, URLResponse)
        var githubCLI: (String, Bool) async -> Data?
    }

    static let shared = AppUpdateService()
    private(set) var release: MochiRelease?
    private(set) var busy = false
    private(set) var message = "Check GitHub for a newer release."
    private(set) var installError: String?
    private(set) var downloadedArchive: URL?
    /// Read each time, because the update helper records it after this app has launched.
    var rollbackApp: URL? { UserDefaults.standard.string(forKey: AppInstaller.rollbackPathKey).map { URL(fileURLWithPath: $0) } }
    private var downloadedChecksum: String?
    private var installerProcess: Process?
    private(set) var lastChecked: Date?
    let currentVersion: String
    private let transport: Transport?
    private let updatesDirectory: URL

    init(currentVersion: String? = nil, transport: Transport? = nil, updatesDirectory: URL = AppInstaller.updatesDirectory) {
        self.updatesDirectory = updatesDirectory
        self.currentVersion = currentVersion ?? AppVersion.display(in: Bundle.main.infoDictionary ?? [:])
        self.transport = transport
    }

    var isNewer: Bool {
        guard let release, let remote = MochiRelease.version(release.tag_name),
              let local = MochiRelease.version(currentVersion) else { return false }
        return local.lexicographicallyPrecedes(remote)
    }

    func backUpCurrentApp() async {
        guard !busy else { return }
        busy = true
        message = "Backing up the installed app…"
        defer { busy = false }
        let source = Bundle.main.bundleURL
        do {
            guard source.pathExtension == "app" else { throw UpdateError.message("Run Mochi from its app bundle to create a backup.") }
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Mochi/Backups/" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let destination = root.appendingPathComponent("Mochi.app")
            try await Task.detached {
                try FileManager.default.copyItem(at: source, to: destination)
            }.value
            UserDefaults.standard.set(destination.path, forKey: AppInstaller.rollbackPathKey)
            message = "Backup saved. To roll back, quit Mochi and copy this app back to Applications."
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch { message = "Backup failed: " + error.localizedDescription }
    }

    private static let websiteReleasesURL = URL(string: "https://trymochi.org/api/releases")!
    private static let githubReleasesURL = URL(string: "https://api.github.com/repos/mochi-notch/mochi/releases?per_page=100")!

    func check() async {
        guard !busy else { return }
        busy = true
        message = "Checking for updates…"
        defer { busy = false }
        do {
            release = MochiRelease.newest(try await loadReleases())
            downloadedArchive = nil
            lastChecked = Date()
            if !isNewer { release = nil }
            message = release == nil ? "No newer version found." : "A newer version is available."
        } catch { message = error.localizedDescription }
    }

    private func loadReleases() async throws -> [MochiRelease] {
        var websiteRequest = URLRequest(url: Self.websiteReleasesURL)
        websiteRequest.timeoutInterval = 15
        websiteRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (websiteData, websiteResponse) = try? await requestData(websiteRequest),
           (websiteResponse as? HTTPURLResponse)?.statusCode == 200,
           let releases = try? JSONDecoder().decode([MochiRelease].self, from: websiteData),
           !releases.isEmpty {
            return releases
        }

        var request = URLRequest(url: Self.githubReleasesURL)
        request.timeoutInterval = 30
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (publicData, response) = try await requestData(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        let data: Data
        if statusCode == 404 {
            guard let privateData = await runGitHubCLI(endpoint: "repos/mochi-notch/mochi/releases?per_page=100") else {
                throw UpdateError.message("Releases are private. Sign in to GitHub CLI with gh auth login, or view releases on GitHub.")
            }
            data = privateData
        } else if statusCode == 403 || statusCode == 429 {
            guard let fallbackData = await runGitHubCLI(endpoint: "repos/mochi-notch/mochi/releases?per_page=100") else {
                throw UpdateError.message("GitHub is unavailable or rate limited. Sign in with gh auth login or try again later.")
            }
            data = fallbackData
        } else {
            guard statusCode == 200 else { throw UpdateError.message("GitHub is unavailable or rate limited. Try again later.") }
            data = publicData
        }
        return try JSONDecoder().decode([MochiRelease].self, from: data)
    }

    func download() async {
        guard !busy, let release else { return }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        guard let archive = release.archive(architecture: architecture),
              let checksum = release.assets.first(where: { $0.name == archive.name + ".sha256" }) else {
            message = "This release has no compatible download with a checksum. View it on GitHub for details."
            return
        }
        busy = true
        message = "Downloading and verifying…"
        defer { busy = false }
        do {
            let sum = try await fetch(checksum)
            guard let expected = String(data: sum, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first,
                  expected.count == 64, expected.allSatisfy({ $0.isHexDigit }) else {
                throw UpdateError.message("The release checksum is invalid. Nothing was installed.")
            }
            let data = try await fetch(archive)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected.lowercased() else { throw UpdateError.message("Download verification failed. Try downloading again.") }
            let folder = updatesDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(archive.name)
            try data.write(to: url, options: .atomic)
            downloadedArchive = url
            downloadedChecksum = actual
            message = "Download verified. Install and Restart saves your current app and restores it if the update fails to start."
        } catch { message = error.localizedDescription }
    }

    func install(rollback: Bool = false) async {
        guard !busy else { return }
        busy = true
        installError = nil
        message = rollback ? "Preparing rollback…" : "Preparing update…"
        defer { busy = false }
        do {
            let archive = rollback ? nil : downloadedArchive
            let previous = rollback ? rollbackApp : nil
            guard rollback ? previous != nil : archive != nil else {
                throw UpdateError.message(rollback ? "No previous version is available to restore." : "Download the update before installing.")
            }
            if let archive {
                let hash = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
                guard hash == downloadedChecksum else { throw UpdateError.message("The downloaded ZIP changed. Download it again.") }
            }
            let current = Bundle.main.bundleURL
            let version = rollback ? nil : release.map { String($0.tag_name.dropFirst()) }
            let prepared = try await Task.detached {
                try AppInstaller.prepare(archive: archive, rollback: previous, current: current, expectedVersion: version)
            }.value
            guard let resource = Bundle.main.url(forResource: "mochi-update", withExtension: "sh") else { throw UpdateError.message("The update helper is missing.") }
            let helper = prepared.receipt.deletingLastPathComponent().appendingPathComponent("install.sh")
            try FileManager.default.copyItem(at: resource, to: helper)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [helper.path, prepared.stage.path, current.path, prepared.backup.path,
                                 AppInstaller.updatesDirectory.appendingPathComponent("result.txt").path,
                                 prepared.receipt.path, String(ProcessInfo.processInfo.processIdentifier), rollback ? "rollback" : "update"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            installerProcess = process
            let ready = URL(fileURLWithPath: prepared.receipt.path + ".installer-ready")
            for _ in 0..<60 {
                if FileManager.default.fileExists(atPath: ready.path) { break }
                guard process.isRunning else { throw UpdateError.message("The update helper could not start. Your app was left unchanged.") }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard FileManager.default.fileExists(atPath: ready.path) else {
                process.terminate()
                throw UpdateError.message("The update helper did not respond. Your app was left unchanged. Try again or install the verified download manually.")
            }
            NSApplication.shared.terminate(nil)
        } catch {
            installerProcess = nil
            message = error.localizedDescription
            installError = message
        }
    }

    func dismissInstallError() { installError = nil }

    func loadInstallResult() {
        if let result = try? String(contentsOf: AppInstaller.updatesDirectory.appendingPathComponent("result.txt"), encoding: .utf8) {
            message = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func fetch(_ asset: MochiRelease.Asset) async throws -> Data {
        let url = asset.browser_download_url
        let isAllowedGitHub = url.host == "github.com" && url.path.hasPrefix("/mochi-notch/mochi/releases/download/")
        let isAllowedWebsite = (url.host == "trymochi.org" || url.host == "www.trymochi.org") && url.path.hasPrefix("/downloads/")
        guard url.scheme == "https", isAllowedGitHub || isAllowedWebsite else {
            throw UpdateError.message("Unexpected release download URL.")
        }
        let (data, response) = try await requestData(URLRequest(url: url, timeoutInterval: 120))
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        if let statusCode, [403, 404, 429].contains(statusCode), let id = asset.id,
           let fallbackData = await runGitHubCLI(endpoint: "repos/mochi-notch/mochi/releases/assets/\(id)", binary: true) {
            return fallbackData
        }
        guard statusCode == 200 else {
            if statusCode == 403 || statusCode == 429 {
                throw UpdateError.message("GitHub rate limited the download. Sign in with gh auth login or try again later.")
            }
            throw UpdateError.message("The download failed. Try again later.")
        }
        return data
    }

    private func requestData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let transport { return try await transport.data(request) }
        return try await URLSession.shared.data(for: request)
    }

    private func runGitHubCLI(endpoint: String, binary: Bool = false) async -> Data? {
        if let transport { return await transport.githubCLI(endpoint, binary) }
        return await Self.githubCLI(endpoint: endpoint, binary: binary)
    }

    nonisolated private static func githubCLI(endpoint: String, binary: Bool = false) async -> Data? {
        await Task.detached {
            let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil as Data? }
            return runProcessWithTimeout(executablePath: executable,
                arguments: ["api", "--hostname", "github.com", endpoint, "-H", binary ? "Accept: application/octet-stream" : "Accept: application/vnd.github+json"],
                environment: ProcessInfo.processInfo.environment,
                commandTimeout: 120)
        }.value
    }

    private enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}
}
