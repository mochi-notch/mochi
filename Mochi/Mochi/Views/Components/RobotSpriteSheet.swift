import AppKit

/// The terminal robot's sprite sheets in the color of a provider that only T3 Code knows about.
/// Each sheet is recolored once per driver.
enum RobotSpriteSheet {
    private static var sheets: [String: NSImage] = [:]

    /// Nil when there is no driver, or the sheet can't be read: draw the original then.
    static func image(_ name: String, driver: String?) -> NSImage? {
        guard let driver else { return nil }
        let key = "\(name)|\(driver)"
        if let sheet = sheets[key] { return sheet }
        guard let original = NSImage(named: name),
              let pixels = original.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let recolored = recolor(pixels, tint: ProviderTint(driver: driver)) else { return nil }
        let sheet = NSImage(cgImage: recolored, size: original.size)
        sheets[key] = sheet
        return sheet
    }

    /// Swaps the robot's five colors for shades of the tint. Sweat, tears and the like keep theirs.
    static func recolor(_ image: CGImage, tint: ProviderTint) -> CGImage? {
        let night = ProviderTint(10, 10, 18)
        let white = ProviderTint(255, 255, 255)
        let swaps: [(from: ProviderTint, to: ProviderTint)] = [
            (ProviderTint(18, 28, 66), tint.mixed(with: night, by: 0.82)),
            (ProviderTint(72, 111, 225), tint.mixed(with: ProviderTint(20, 20, 30), by: 0.12)),
            (ProviderTint(132, 171, 255), tint.mixed(with: white, by: 0.4)),
            (ProviderTint(19, 34, 72), tint.mixed(with: ProviderTint(12, 12, 20), by: 0.86)),
            (ProviderTint(162, 234, 255), tint.mixed(with: white, by: 0.78)),
        ]
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height * 4
        let bytes = data.bindMemory(to: UInt8.self, capacity: count)
        for pixel in stride(from: 0, to: count, by: 4) where bytes[pixel + 3] == 255 {
            let color = ProviderTint(Int(bytes[pixel]), Int(bytes[pixel + 1]), Int(bytes[pixel + 2]))
            // Color matching can move a channel by a step or two.
            guard let swap = swaps.first(where: { $0.from.isClose(to: color) }) else { continue }
            bytes[pixel] = UInt8(swap.to.red)
            bytes[pixel + 1] = UInt8(swap.to.green)
            bytes[pixel + 2] = UInt8(swap.to.blue)
        }
        return context.makeImage()
    }
}
