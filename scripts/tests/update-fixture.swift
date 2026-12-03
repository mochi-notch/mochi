import Foundation
@main struct Fixture {
    static func main() {
        if Bundle.main.object(forInfoDictionaryKey: "TestConfirmsLaunch") as? Bool == true,
           let path = ProcessInfo.processInfo.environment["MOCHI_UPDATE_RECEIPT"] {
            try? Data("ready".utf8).write(to: URL(fileURLWithPath: path))
        }
        Thread.sleep(forTimeInterval: 90)
    }
}
