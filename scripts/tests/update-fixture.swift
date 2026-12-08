import Foundation
import AppKit
@main struct Fixture {
    static func main() {
        if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--handoff" {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            var arguments = Array(CommandLine.arguments.dropFirst(2))
            arguments += [String(ProcessInfo.processInfo.processIdentifier), "update"]
            helper.arguments = arguments
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            do { try helper.run() } catch { exit(2) }
            DispatchQueue.main.async { app.terminate(nil) }
            app.run()
            return
        }
        if Bundle.main.object(forInfoDictionaryKey: "TestConfirmsLaunch") as? Bool == true,
           let path = ProcessInfo.processInfo.environment["MOCHI_UPDATE_RECEIPT"] {
            try? Data("ready".utf8).write(to: URL(fileURLWithPath: path))
        }
        Thread.sleep(forTimeInterval: 90)
    }
}
