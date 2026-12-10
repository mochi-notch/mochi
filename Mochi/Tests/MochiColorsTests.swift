import AppKit
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class MochiColorsTests: XCTestCase {
    private let levels: [(name: String, base: CGFloat, increased: CGFloat)] = [
        ("ink.primary", 0.90, 1.00),
        ("ink.secondary", 0.55, 0.80),
        ("ink.tertiary", 0.40, 0.65),
        ("ink.quaternary", 0.25, 0.50),
        ("fill.primary", 0.16, 0.28),
        ("fill.secondary", 0.08, 0.16),
        ("fill.tertiary", 0.04, 0.10),
        ("fill.separator", 0.10, 0.35),
    ]

    private let tokens: [(name: String, color: Color)] = [
        ("ink.primary", MochiInk.primary),
        ("ink.secondary", MochiInk.secondary),
        ("ink.tertiary", MochiInk.tertiary),
        ("ink.quaternary", MochiInk.quaternary),
        ("fill.primary", MochiFill.primary),
        ("fill.secondary", MochiFill.secondary),
        ("fill.tertiary", MochiFill.tertiary),
        ("fill.separator", MochiFill.separator),
    ]

    func testAlphaMappingPicksBaseOrIncreased() {
        for level in levels {
            XCTAssertEqual(
                MochiColorTokens.alpha(level.base, increased: level.increased, highContrast: false),
                level.base,
                level.name
            )
            XCTAssertEqual(
                MochiColorTokens.alpha(level.base, increased: level.increased, highContrast: true),
                level.increased,
                level.name
            )
            XCTAssertGreaterThan(level.increased, level.base, level.name)
        }
    }

    private func resolvedAlpha(_ color: Color, appearance: NSAppearance) -> CGFloat? {
        var alpha: CGFloat?
        appearance.performAsCurrentDrawingAppearance {
            alpha = NSColor(color).usingColorSpace(.deviceRGB)?.alphaComponent
        }
        return alpha
    }

    func testTokensResolveToBaseAlphaInDarkAqua() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        for (token, level) in zip(tokens, levels) {
            let alpha = try XCTUnwrap(resolvedAlpha(token.color, appearance: appearance), token.name)
            XCTAssertEqual(alpha, level.base, accuracy: 0.01, token.name)
        }
    }

    /// The settings window follows the system, so in light mode the same tokens draw black ink.
    func testTokensResolveToBlackWithBaseAlphaInAqua() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        for (token, level) in zip(tokens, levels) {
            var color: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                color = NSColor(token.color).usingColorSpace(.deviceRGB)
            }
            let resolved = try XCTUnwrap(color, token.name)
            XCTAssertEqual(resolved.alphaComponent, level.base, accuracy: 0.01, token.name)
            XCTAssertEqual(resolved.redComponent, 0, accuracy: 0.01, token.name)
        }
    }

    func testTokensStayWhiteInDarkAqua() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        var color: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor(MochiInk.primary).usingColorSpace(.deviceRGB)
        }
        XCTAssertEqual(try XCTUnwrap(color).redComponent, 1, accuracy: 0.01)
    }

    /// AppKit won't build a high-contrast appearance on request (it hands back plain DarkAqua),
    /// so this checks that a dark appearance never reads as high contrast, and the next test
    /// drives the dynamic colour with high contrast forced on.
    func testDarkAquaIsNotHighContrast() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        XCTAssertFalse(MochiColorTokens.isHighContrast(appearance))
    }

    func testDynamicColorResolvesToIncreasedAlphaUnderHighContrast() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        for level in levels {
            let strong = MochiColorTokens.nsColor(level.base, increased: level.increased, highContrast: { _ in true })
            let normal = MochiColorTokens.nsColor(level.base, increased: level.increased, highContrast: { _ in false })
            let strongAlpha = try XCTUnwrap(resolvedAlpha(Color(nsColor: strong), appearance: appearance), level.name)
            let normalAlpha = try XCTUnwrap(resolvedAlpha(Color(nsColor: normal), appearance: appearance), level.name)
            XCTAssertEqual(strongAlpha, level.increased, accuracy: 0.01, level.name)
            XCTAssertEqual(normalAlpha, level.base, accuracy: 0.01, level.name)
        }
    }

    func testTerminalRedIsSystemRed() {
        XCTAssertEqual(TerminalColors.red, Color(nsColor: .systemRed))
    }
}
