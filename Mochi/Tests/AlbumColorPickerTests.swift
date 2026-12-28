import AppKit
import XCTest
@testable import Mochi

@MainActor
final class AlbumColorPickerTests: XCTestCase {
    private typealias RGB = (red: Double, green: Double, blue: Double)

    private func palette(_ parts: [(RGB, Int)]) -> WaveformPalette {
        AlbumColorPicker.palette(from: parts.flatMap { color, count in
            Array(repeating: OklabColor(red: color.red, green: color.green, blue: color.blue), count: count)
        })
    }

    private func hue(_ color: RGB) -> Double {
        OklabColor(red: color.red, green: color.green, blue: color.blue).hue
    }

    /// A cover split down the middle, as PNG data.
    private func cover(left: NSColor, right: NSColor) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        left.setFill()
        NSRect(x: 0, y: 0, width: 100, height: 200).fill()
        right.setFill()
        NSRect(x: 100, y: 0, width: 100, height: 200).fill()
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testOklabRoundTripsThroughRGB() {
        for color in [(0.9, 0.1, 0.2), (0.0, 0.05, 0.4), (1.0, 1.0, 1.0), (0.2, 0.7, 0.3)] {
            let rgb = OklabColor(red: color.0, green: color.1, blue: color.2).rgb
            XCTAssertEqual(rgb.red, color.0, accuracy: 0.002)
            XCTAssertEqual(rgb.green, color.1, accuracy: 0.002)
            XCTAssertEqual(rgb.blue, color.2, accuracy: 0.002)
        }
    }

    func testBlackAndWhiteCoversGetNoInventedColour() {
        XCTAssertEqual(palette([((0, 0, 0), 500), ((1, 1, 1), 300), ((0.5, 0.5, 0.5), 200)]), .neutral)
        XCTAssertEqual(palette([((0, 0, 0), 100)]), .neutral)
        // A stray coloured pixel is noise, not the cover's colour.
        XCTAssertEqual(palette([((0.1, 0.1, 0.1), 1000), ((1, 0, 0), 5)]), .neutral)
    }

    func testBarsFadeToALighterShadeOfTheSameColour() {
        for color: RGB in [(0.9, 0, 0), (0, 0.05, 0.4), (0.2, 0.7, 0.3)] {
            let palette = palette([(color, 100)])
            for shade in [palette.main, palette.end] { XCTAssertLessThan(shade.hueDistance(to: hue(color)), 3) }
            XCTAssertGreaterThan(palette.end.lightness, palette.main.lightness)
        }
    }

    /// The Melodic Blue: muted blue water fills the cover, with a few bright painted stripes.
    func testMutedColourFillingTheCoverBeatsSmallBrightStripes() {
        let water: RGB = (0.29, 0.35, 0.40)
        let palette = palette([(water, 860), ((0.55, 0.25, 0.22), 50), ((0.55, 0.45, 0.25), 45), ((0.3, 0.35, 0.5), 45)])
        XCTAssertLessThan(palette.main.hueDistance(to: hue(water)), 22)
    }

    func testBrightSubjectBeatsANearlyGreyBackground() {
        let palette = palette([((0.25, 0.2, 0.17), 800), ((0.95, 0.1, 0.15), 200)])
        XCTAssertLessThan(palette.main.hueDistance(to: hue((0.95, 0.1, 0.15))), 8)
    }

    func testDarkColoursAreLiftedToShowOnTheNotch() {
        for color: RGB in [(0.25, 0, 0), (0, 0.05, 0.3), (0, 0.2, 0.05)] {
            let palette = palette([(color, 100)])
            for shade in [palette.main, palette.end] {
                XCTAssertGreaterThanOrEqual(shade.lightness, 0.679)
                XCTAssertGreaterThan(shade.chroma, 0.04)
            }
        }
    }

    func testReadsImageDataAndRejectsAnythingElse() throws {
        let data = try cover(left: NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1), right: .black)
        let palette = try XCTUnwrap(AlbumColorPicker.palette(fromImageData: data))
        XCTAssertLessThan(palette.main.hueDistance(to: hue((0.9, 0.1, 0.1))), 12)
        XCTAssertNil(AlbumColorPicker.palette(fromImageData: Data("not an image".utf8)))
    }

    func testASongWithoutACoverDropsThePreviousSongsColours() async throws {
        let hex = try cover(left: .red, right: .red).map { String(format: "%02X", $0) }.joined()
        let song = CoverSong(cover: "«data tdta\(hex)»")
        let name = "AlbumColorPickerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let service = MusicService(
            isRunning: { $0 == .appleMusic },
            executeScript: { await song.run($0) },
            defaults: defaults
        )

        await service.refresh(.appleMusic)
        for _ in 0..<300 where service.artwork == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(service.artwork?.size, NSSize(width: 200, height: 200))
        XCTAssertNotEqual(service.palette, .fallback)

        await song.next()
        await service.refresh(.appleMusic)
        for _ in 0..<300 where service.palette != .fallback { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(service.artwork)
        XCTAssertEqual(service.palette, .fallback)
    }
}

/// Apple Music playing one song with a cover, then one without.
private actor CoverSong {
    private var id = "0123456789ABCDEF"
    private var cover: String?

    init(cover: String) { self.cover = cover }

    func next() {
        id = "FEDCBA9876543210"
        cover = nil
    }

    func run(_ script: String) -> String? {
        if script.contains("raw data of artwork") { return cover }
        return ["playing", id, "Song", "Artist", "Album", "200", "5", "false", "off"].joined(separator: "\u{1F}")
    }
}
