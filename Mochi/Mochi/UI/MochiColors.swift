import AppKit
import SwiftUI

/// Shared adaptive alpha logic for the white-on-dark color tokens.
nonisolated enum MochiColorTokens {
    /// Picks the base alpha normally and the stronger alpha under Increase Contrast.
    nonisolated static func alpha(_ base: CGFloat, increased: CGFloat, highContrast: Bool) -> CGFloat {
        highContrast ? increased : base
    }

    /// True when the appearance resolves to one of the Increase Contrast variants.
    nonisolated static func isHighContrast(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [
            .darkAqua,
            .aqua,
            .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastAqua,
        ])
        return match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
    }

    /// A dynamic white-with-alpha (black in light mode) NSColor that strengthens under Increase Contrast.
    /// `highContrast` is injectable because AppKit won't construct a high-contrast appearance on
    /// request: `NSAppearance(named: .accessibilityHighContrastDarkAqua)` returns plain DarkAqua.
    /// Only the system produces one, when Increase Contrast is on.
    nonisolated static func nsColor(
        _ base: CGFloat,
        increased: CGFloat,
        highContrast: @escaping @Sendable (NSAppearance) -> Bool = { isHighContrast($0) }
    ) -> NSColor {
        NSColor(name: nil, dynamicProvider: { appearance in
            let resolved = MochiColorTokens.alpha(base, increased: increased, highContrast: highContrast(appearance))
            // White ink on the dark notch; black ink in a light window such as Settings.
            return NSColor(white: isDark(appearance) ? 1 : 0, alpha: resolved)
        })
    }

    /// True for the dark appearances, including their Increase Contrast variants.
    nonisolated static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The same dynamic color as a SwiftUI Color.
    nonisolated static func adaptive(_ base: CGFloat, increased: CGFloat) -> Color {
        Color(nsColor: nsColor(base, increased: increased))
    }
}

/// Text and icon colors on the dark notch.
nonisolated enum MochiInk {
    /// Main text and key icons.
    static let primary = MochiColorTokens.adaptive(0.90, increased: 1.00)
    /// Supporting text and secondary icons.
    static let secondary = MochiColorTokens.adaptive(0.55, increased: 0.80)
    /// Placeholder-level text and idle icons.
    static let tertiary = MochiColorTokens.adaptive(0.40, increased: 0.65)
    /// Disabled or barely-there text and icons.
    static let quaternary = MochiColorTokens.adaptive(0.25, increased: 0.50)
}

/// Backgrounds, tracks, hover states and strokes on the dark notch.
nonisolated enum MochiFill {
    /// Strong fills such as selected pills and progress tracks.
    static let primary = MochiColorTokens.adaptive(0.16, increased: 0.28)
    /// Hover states and standard control backgrounds.
    static let secondary = MochiColorTokens.adaptive(0.08, increased: 0.16)
    /// Faint card and row backgrounds.
    static let tertiary = MochiColorTokens.adaptive(0.04, increased: 0.10)
    /// Hairlines, dividers and outline strokes.
    static let separator = MochiColorTokens.adaptive(0.10, increased: 0.35)
}
