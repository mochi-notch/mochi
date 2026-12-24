import Foundation
import Security

nonisolated enum AppInstaller {
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let reason) = self { return reason }; return nil }
    }

    static let rollbackPathKey = "updateRollbackPath"

    static var updatesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Mochi/Updates")
    }

    static func isApplicationDestination(_ current: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let folders = [URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)]
        return current.pathExtension == "app" && folders.contains(current.standardizedFileURL.deletingLastPathComponent())
    }

    private static let copyTimeout: TimeInterval = 120

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 60) throws -> Data {
        guard let result = runProcess(executable: executable, arguments: arguments, timeout: timeout),
              result.status == 0, result.isOutputComplete else {
            throw Failure.invalid("App verification or staging failed. The installed app was not changed.")
        }
        return result.output
    }

    /// What every release is signed with, so an update must be too, even for an installed app that isn't.
    static let publisherRequirement =
        #"identifier "com.mktaher.mochi" and anchor apple generic and certificate leaf[subject.OU] = "AT5J462NBF""#

    private static let cleanUpDelay: Duration = .seconds(30)

    /// Clears what earlier updates left behind, after the helper that may have launched this copy is done with it.
    static func cleanUpAfterLaunch() {
        let current = Bundle.main.bundleURL
        guard isApplicationDestination(current) else { return }
        let launch = Date()
        Task.detached(priority: .background) {
            try? await Task.sleep(for: cleanUpDelay)
            let rollback = UserDefaults.standard.string(forKey: rollbackPathKey).map { URL(fileURLWithPath: $0) }
            cleanUp(applications: current.deletingLastPathComponent(), updates: updatesDirectory, keeping: rollback, addedBefore: launch)
        }
    }

    /// Removes only what the updater names itself. Copies to go back to stay unless `rollback` is there to replace them.
    static func cleanUp(applications: URL, updates: URL, keeping rollback: URL?, addedBefore cutoff: Date = .distantFuture) {
        let hasRollback = rollback.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        removeFolders(in: applications, addedBefore: cutoff) { name in
            if let id = name.between(".Mochi-rollback-", ".app"), isUpdateID(id) {
                return hasRollback && name != rollback?.lastPathComponent
            }
            return [".app", ".app.failed.app"].contains { name.between(".Mochi-", $0).map(isUpdateID) == true }
        }
        removeFolders(in: updates, addedBefore: cutoff, where: isUpdateID)
    }

    private static func removeFolders(in parent: URL, addedBefore cutoff: Date, where isLeftover: (String) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for url in names.filter(isLeftover).map({ parent.appendingPathComponent($0) }) {
            // The date added, because a copied app keeps the creation date of the one it was copied from.
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .addedToDirectoryDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let added = values.addedToDirectoryDate, added < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func isUpdateID(_ text: String) -> Bool {
        UUID(uuidString: text)?.uuidString == text
    }

    static func validate(
        _ app: URL, current: URL, expectedVersion: String? = nil, publisher: String = publisherRequirement
    ) throws {
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.mktaher.mochi",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure.invalid("The download does not contain a valid Mochi app.")
        }
        // Read by the system rather than lipo, which exists only on Macs with Apple's developer tools.
        #if arch(arm64)
        let processor = NSBundleExecutableArchitectureARM64
        #else
        let processor = NSBundleExecutableArchitectureX86_64
        #endif
        guard bundle.executableArchitectures?.contains(where: { $0.intValue == processor }) == true else {
            throw Failure.invalid("This copy of Mochi is for a Mac with a different processor.")
        }
        if let expectedVersion, bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String != expectedVersion {
            throw Failure.invalid("The downloaded app version does not match the release.")
        }
        if expectedVersion != nil, bundle.object(forInfoDictionaryKey: "MochiUpdateProtocolVersion") as? Int != 1 {
            throw Failure.invalid("This older release does not support automatic restart confirmation. Install it manually instead.")
        }
        if let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String {
            let parts = minimum.split(separator: ".").compactMap { Int($0) }
            let version = OperatingSystemVersion(majorVersion: parts.first ?? 0, minorVersion: parts.count > 1 ? parts[1] : 0, patchVersion: parts.count > 2 ? parts[2] : 0)
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(version) else { throw Failure.invalid("This release requires a newer version of macOS.") }
        }
        _ = try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        if expectedVersion != nil {
            var requirement: SecRequirement?
            var candidate: SecStaticCode?
            guard SecRequirementCreateWithString(publisher as CFString, [], &requirement) == errSecSuccess,
                  SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess,
                  let candidate, let requirement,
                  SecStaticCodeCheckValidity(candidate, [], requirement) == errSecSuccess else {
                throw Failure.invalid("The update is not signed by Mochi’s publisher. Install it manually only after checking its source.")
            }
        }
        // A certificate-signed installation must only accept copies satisfying its existing identity.
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(current as CFURL, [], &code) == errSecSuccess, let code else { throw Failure.invalid("Could not verify the installed app identity.") }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { throw Failure.invalid("Could not read the app signature.") }
        let info = information as? [String: Any] ?? [:]
        if info[kSecCodeInfoCertificates as String] != nil {
            var requirement: SecRequirement?
            var candidate: SecStaticCode?
            guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
                  SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess,
                  let candidate, let requirement,
                  SecStaticCodeCheckValidity(candidate, [], requirement) == errSecSuccess else {
                throw Failure.invalid("The update uses a different signing identity. Install it manually only after checking its source.")
            }
        }
    }

    static func prepare(archive: URL?, rollback: URL?, current: URL, expectedVersion: String?) throws -> (stage: URL, backup: URL, receipt: URL) {
        let fm = FileManager.default
        guard isApplicationDestination(current),
              !((try? current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true) else {
            throw Failure.invalid("Move Mochi to Applications before installing updates.")
        }
        guard fm.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            throw Failure.invalid("Mochi cannot write to its Applications folder. Move it to your home folder’s Applications folder to use automatic updates, or install the verified download manually.")
        }
        try fm.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        let work = updatesDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let source: URL
        if let archive {
            let metadata = try run("/usr/bin/unzip", ["-Z", "-l", archive.path])
            guard let rows = String(data: metadata, encoding: .utf8), !rows.split(separator: "\n").contains(where: { $0.hasPrefix("l") }) else {
                throw Failure.invalid("Release archives containing symbolic links are not supported.")
            }
            let listing = try run("/usr/bin/unzip", ["-Z1", archive.path])
            guard let names = String(data: listing, encoding: .utf8), !names.isEmpty,
                  names.split(separator: "\n").allSatisfy({ !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) else {
                throw Failure.invalid("The ZIP contains unsafe paths.")
            }
            let unpacked = work.appendingPathComponent("Unpacked")
            try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
            _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path], timeout: copyTimeout)
            source = unpacked.appendingPathComponent("Mochi.app")
            // Reject links in release archives before using any extracted executable.
            let enumerator = fm.enumerator(at: unpacked, includingPropertiesForKeys: [.isSymbolicLinkKey])
            while let url = enumerator?.nextObject() as? URL {
                if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    throw Failure.invalid("Release archives containing symbolic links are not supported.")
                }
            }
        } else if let rollback { source = rollback }
        else { throw Failure.invalid("Download an update first.") }
        try validate(source, current: current, expectedVersion: expectedVersion)
        let stage = current.deletingLastPathComponent().appendingPathComponent(".Mochi-\(UUID().uuidString).app")
        _ = try run("/usr/bin/ditto", [source.path, stage.path], timeout: copyTimeout)
        try validate(stage, current: current, expectedVersion: expectedVersion)
        // Backup stays on the same volume so both renames are atomic.
        let backup = current.deletingLastPathComponent().appendingPathComponent(".Mochi-rollback-\(UUID().uuidString).app")
        return (stage, backup, work.appendingPathComponent("ready"))
    }

    static func acknowledgeLaunch() {
        guard let path = ProcessInfo.processInfo.environment["MOCHI_UPDATE_RECEIPT"],
              path.hasPrefix(updatesDirectory.path + "/"), URL(fileURLWithPath: path).lastPathComponent == "ready" else { return }
        try? Data("ready".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

private nonisolated extension String {
    /// The text between `prefix` and `suffix`, or nil when this isn't all three.
    func between(_ prefix: String, _ suffix: String) -> String? {
        guard hasPrefix(prefix), hasSuffix(suffix), count >= prefix.count + suffix.count else { return nil }
        return String(dropFirst(prefix.count).dropLast(suffix.count))
    }
}
