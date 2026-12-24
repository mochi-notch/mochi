import Foundation
@main struct Check {
    static func run(_ exe: String, _ args: [String]) throws -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        try p.run(); p.waitUntilExit(); return p.terminationStatus
    }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mochi-transaction-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for fails in [false, true] {
            let dir = root.appendingPathComponent(fails ? "failure" : "success")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            func app(_ name: String, confirms: Bool, version: String) throws -> URL {
                let bundle = dir.appendingPathComponent(name + ".app")
                let mac = bundle.appendingPathComponent("Contents/MacOS")
                try fm.createDirectory(at: mac, withIntermediateDirectories: true)
                try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: mac.appendingPathComponent("Mochi"))
                let info: [String: Any] = ["CFBundleIdentifier": "com.mktaher.mochi.update-fixture.\(UUID().uuidString)", "CFBundleExecutable": "Mochi", "CFBundleName": "Mochi Update Fixture", "CFBundlePackageType": "APPL", "CFBundleVersion": version, "TestConfirmsLaunch": confirms, "LSUIElement": true]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
                let signature = try run("/usr/bin/codesign", ["--force", "--sign", "-", bundle.path])
                precondition(signature == 0)
                return bundle
            }
            let target = try app("Mochi", confirms: false, version: "1")
            let stage = try app("Stage", confirms: !fails, version: "2")
            let backup = dir.appendingPathComponent("Backup.app")
            let result = dir.appendingPathComponent("result.txt")
            let receipt = dir.appendingPathComponent("ready")
            let status: Int32
            if fails {
                status = try run("/bin/bash", [CommandLine.arguments[2], stage.path, target.path, backup.path, result.path, receipt.path, "99999999", "update"])
            } else {
                status = try run(CommandLine.arguments[1], ["--handoff", CommandLine.arguments[2], stage.path, target.path, backup.path, result.path, receipt.path])
                for _ in 0..<450 {
                    if fm.fileExists(atPath: result.path) { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                precondition(fm.fileExists(atPath: receipt.path + ".installer-ready"))
            }
            let text = try String(contentsOf: result, encoding: .utf8)
            let info = NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist"))!
            precondition(info["CFBundleVersion"] as? String == (fails ? "1" : "2"))
            // A failed update moves the copy back, so nothing is left over.
            precondition(fm.fileExists(atPath: backup.path) == !fails)
            precondition(fails ? text.contains("restored") : text.contains("successfully"))
            print(fails ? "Startup failure rollback passed" : "Install, startup confirmation, and retained backup passed", status)
            _ = try run("/usr/bin/pkill", ["-f", target.path + "/Contents/MacOS/Mochi"])
        }
        print("Disposable transaction fixtures:", root.path)
    }
}
