import AppKit
import SwiftUI

/// CLI builds can carry newer scenes as PNGs alongside an older asset catalog.
/// SwiftUI's name lookup does not resolve those files reliably on a fresh launch.
@MainActor enum IslandBackgroundImage {
    private static var images: [URL: NSImage] = [:]

    static func image(named name: String, bundle: Bundle = .main) -> Image {
        if let url = bundle.url(forResource: name, withExtension: "png") {
            if let cached = images[url] { return Image(nsImage: cached) }
            if let loaded = NSImage(contentsOf: url) {
                images[url] = loaded
                return Image(nsImage: loaded)
            }
        }
        return Image(name, bundle: bundle)
    }
}
