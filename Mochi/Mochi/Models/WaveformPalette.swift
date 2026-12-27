import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// The album cover's main colour and a shade the waveform fades to.
nonisolated struct WaveformPalette: Equatable, Sendable {
    let main: OklabColor
    let end: OklabColor

    /// Peach to lavender, matching the panel accents.
    static let fallback = WaveformPalette(
        main: OklabColor(red: 1.0, green: 0.78, blue: 0.70),
        end: OklabColor(red: 0.76, green: 0.71, blue: 1.0)
    )

    /// White to silver, for covers without any real colour.
    static let neutral = WaveformPalette(
        main: OklabColor(lightness: 0.96, a: 0, b: 0),
        end: OklabColor(lightness: 0.74, a: 0, b: 0)
    )

    /// The main colour, also used for the artist name and other music accents.
    var start: Color { main.color }

    func color(at fraction: Double) -> Color {
        main.mixed(with: end, by: min(1, max(0, fraction))).color
    }
}

/// A colour in Oklab, where equal lightness looks equally bright whatever the hue. That keeps
/// blends from turning muddy, and lets dark cover colours be lifted without changing their hue.
nonisolated struct OklabColor: Equatable, Sendable {
    var lightness: Double
    var a: Double
    var b: Double

    var chroma: Double { hypot(a, b) }
    /// Degrees, 0..<360.
    var hue: Double {
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// Degrees around the colour wheel, 0...180.
    func hueDistance(to other: Double) -> Double {
        let distance = abs(hue - other)
        return min(distance, 360 - distance)
    }

    init(lightness: Double, a: Double, b: Double) {
        self.lightness = lightness
        self.a = a
        self.b = b
    }

    /// From sRGB components in 0...1.
    init(red: Double, green: Double, blue: Double) {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        self.init(
            lightness: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    /// Linear sRGB. Outside 0...1 when a screen cannot show the colour.
    private var linearRGB: (red: Double, green: Double, blue: Double) {
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    private var isDisplayable: Bool {
        let rgb = linearRGB
        return [rgb.red, rgb.green, rgb.blue].allSatisfy { (-0.0005...1.0005).contains($0) }
    }

    /// sRGB components in 0...1.
    var rgb: (red: Double, green: Double, blue: Double) {
        func encoded(_ value: Double) -> Double {
            let value = min(1, max(0, value))
            return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        let linear = linearRGB
        return (encoded(linear.red), encoded(linear.green), encoded(linear.blue))
    }

    var color: Color {
        let rgb = rgb
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    func mixed(with other: OklabColor, by fraction: Double) -> OklabColor {
        OklabColor(
            lightness: lightness + (other.lightness - lightness) * fraction,
            a: a + (other.a - a) * fraction,
            b: b + (other.b - b) * fraction
        )
    }

    /// The same hue at a new lightness and chroma, muted only as far as the screen needs.
    func with(lightness: Double, chroma target: Double) -> OklabColor {
        guard chroma > 0 else { return OklabColor(lightness: lightness, a: 0, b: 0) }
        func scaled(_ chroma: Double) -> OklabColor {
            OklabColor(lightness: lightness, a: a / self.chroma * chroma, b: b / self.chroma * chroma)
        }
        guard !scaled(target).isDisplayable else { return scaled(target) }
        var low = 0.0, high = target
        for _ in 0..<12 {
            let middle = (low + high) / 2
            if scaled(middle).isDisplayable { low = middle } else { high = middle }
        }
        return scaled(low)
    }
}

/// Finds the colour that covers most of an album cover, so the bars look like the cover at a glance.
nonisolated enum AlbumColorPicker {
    /// Covers are read at this size: plenty for colour, and quick for any artwork.
    private static let sampleSize = 64
    private static let hueBins = 72
    /// Below these a pixel counts as grey or black. Low enough to keep muted colours, such as grey-blue water.
    private static let minimumChroma = 0.018
    private static let minimumLightness = 0.15
    /// Covers with less colour than this, by area and on average, count as black and white.
    private static let minimumColourfulShare = 0.012
    private static let minimumAverageChroma = 0.0035
    /// Degrees either side of the main hue that belong to the same colour.
    private static let hueSpread = 22.0
    /// Dark cover colours are lifted to this so they show on the black notch.
    private static let displayLightness = 0.68...0.92
    /// Muted colours get stronger so they still read as a colour on thin bars, but stay soft.
    private static let chromaBoost = 1.7
    private static let minimumDisplayChroma = 0.075
    private static let maximumBoostedChroma = 0.16

    /// Nil when the data is not a readable image.
    static func palette(fromImageData data: Data) -> WaveformPalette? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: sampleSize
              ] as CFDictionary),
              let pixels = samples(from: image) else { return nil }
        return palette(from: pixels)
    }

    static func palette(from pixels: [OklabColor]) -> WaveformPalette {
        let colourful = pixels.filter { $0.chroma >= minimumChroma && $0.lightness >= minimumLightness }
        let total = Double(pixels.count), colour = colourful.reduce(0) { $0 + $1.chroma }
        guard total > 0, Double(colourful.count) >= total * minimumColourfulShare,
              colour >= total * minimumAverageChroma else { return .neutral }

        // Every pixel adds its strength of colour, so area decides unless a colour is barely there.
        var bins = [Double](repeating: 0, count: hueBins)
        for pixel in colourful {
            bins[Int(pixel.hue / 360 * Double(hueBins)) % hueBins] += pixel.chroma
        }
        // Typed step by step: as one expression this is too slow for older Swift compilers to check.
        let scores: [Double] = (0..<hueBins).map { (bin: Int) -> Double in
            var score = 0.0
            for offset in -3...3 {
                let weight = Double(4 - abs(offset))
                score += bins[(bin + offset + hueBins) % hueBins] * weight
            }
            return score
        }
        let peak = scores.indices.max { scores[$0] < scores[$1] } ?? 0
        let hue = (Double(peak) + 0.5) * 360 / Double(hueBins)

        let main = readable(average(colourful.filter { $0.hueDistance(to: hue) <= hueSpread }))
        // A lighter shade of the same colour, never a second one.
        let end = main.with(lightness: min(0.94, main.lightness + 0.16), chroma: main.chroma * 0.65)
        return WaveformPalette(main: main, end: end)
    }

    /// Stronger pixels count for more, so shadows do not dull the result.
    private static func average(_ pixels: [OklabColor]) -> OklabColor {
        var sum = OklabColor(lightness: 0, a: 0, b: 0), total = 0.0
        for pixel in pixels {
            let weight = pixel.chroma * pixel.chroma
            sum.lightness += pixel.lightness * weight
            sum.a += pixel.a * weight
            sum.b += pixel.b * weight
            total += weight
        }
        guard total > 0 else { return sum }
        return OklabColor(lightness: sum.lightness / total, a: sum.a / total, b: sum.b / total)
    }

    private static func readable(_ color: OklabColor) -> OklabColor {
        let boosted = min(max(color.chroma * chromaBoost, minimumDisplayChroma), max(maximumBoostedChroma, color.chroma * 1.2))
        return color.with(
            lightness: min(max(color.lightness, displayLightness.lowerBound), displayLightness.upperBound),
            chroma: boosted
        )
    }

    private static func samples(from image: CGImage) -> [OklabColor]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { (index: Int) -> OklabColor in
            let red = Double(bytes[index]) / 255
            let green = Double(bytes[index + 1]) / 255
            let blue = Double(bytes[index + 2]) / 255
            return OklabColor(red: red, green: green, blue: blue)
        }
    }
}
