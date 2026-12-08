import Foundation
import Security

nonisolated enum AppInstaller {
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let reason) = self { return reason }; return nil }
    }

    static var updatesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Mochi/Updates")
    }

    static func isApplicationDestination(_ current: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let folders = [URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)]
        return current.pathExtension == "app" && folders.contains(current.standardizedFileURL.deletingLastPathComponent())
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.invalid("App verification or staging failed. The installed app was not changed.") }
        return data
    }

    static func validate(_ app: URL, current: URL, expectedVersion: String? = nil) throws {
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.mktaher.mochi",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure.invalid("The download does not contain a valid Mochi app.")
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
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        _ = try run("/usr/bin/lipo", ["-verify_arch", architecture, executable.path])
        // A certificate-signed installation must only accept updates satisfying its existing identity.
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
            _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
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
        _ = try run("/usr/bin/ditto", [source.path, stage.path])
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
