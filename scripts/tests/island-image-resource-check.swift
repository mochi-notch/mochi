import AppKit
import SwiftUI

@main @MainActor struct Check {
    static func main() {
        // Do not prime NSImage's named cache before calling the production loader.
        let image = IslandBackgroundImage.image(named: "WinterIsland")
        let renderer = ImageRenderer(content: image.resizable().frame(width: 120, height: 30))
        guard let cg = renderer.cgImage, let data = cg.dataProvider?.data else { fatalError("Missing scene render") }
        let bytes = CFDataGetBytePtr(data)!
        precondition((0..<CFDataGetLength(data)).contains { bytes[$0] != 0 }, "Winter rendered as a blank image")
        let cached = ImageRenderer(content: IslandBackgroundImage.image(named: "WinterIsland").resizable().frame(width: 120, height: 30))
        precondition(cached.cgImage?.dataProvider?.data == data, "Cached image differs from the initial scene")
        print("Winter cold-start and cached renders contain scene pixels.")
    }
}
