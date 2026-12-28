import AppKit
import SwiftUI

/// Accent colours for the glass panel. Peach is Claude's, lavender replaces the old mint.
nonisolated enum MochiAccent {
    static let peach = Color(red: 1.0, green: 0.78, blue: 0.70)
    static let lavender = Color(red: 0.76, green: 0.71, blue: 1.0)
    static let warning = Color(red: 1.0, green: 0.54, blue: 0.45)
    /// Charging and a full battery.
    static let mint = Color(red: 0.60, green: 0.92, blue: 0.68)
}

/// Blurs whatever is behind the window (the desktop or apps under the notch).
struct BehindWindowBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

/// The notch outline below its top corners: straight sides, moved in by the width of those corners.
struct GlassOutline: Equatable {
    var inset: CGFloat = 0
    var bottomRadius: CGFloat = 0
    /// Stretches the glass past the panel's edges, at once when set and easing back when cleared, for a
    /// clip shape that doesn't move in step with the glass. Otherwise a gap would show along the sides.
    var overscans = false

    /// `NotchShape` corners are quadratic curves. A circle this much smaller stays within
    /// a third of a point of them.
    static let circleRatio: CGFloat = 20.5 / 24
    static let overscan = CGSize(width: 1.3, height: 1.15)

    init() {}

    init(topCornerRadius: CGFloat, bottomCornerRadius: CGFloat, overscans: Bool = false) {
        inset = topCornerRadius
        bottomRadius = bottomCornerRadius * Self.circleRatio
        self.overscans = overscans
    }
}

/// The expanded panel's dark liquid glass: solid black across the camera row so the
/// notch still reads as one shape, then frosted, see-through glass below it.
struct ExpandedGlassBackground: View {
    let solidHeight: CGFloat
    /// The panel's outline.
    var shape: AnyShape = AnyShape(Rectangle())
    /// The same outline as a plain rounded rectangle, so the glass's own rim and highlights follow the notch.
    var outline = GlassOutline()
    /// 0 is solid black, 1 is the full frosted glass.
    var strength: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// How dark the glass is below the camera row: 1 at "Solid", about 0.12 at full glass.
    nonisolated static func tintOpacity(strength: Double) -> Double {
        let glass = min(1, max(0, strength))
        return 0.12 + (1 - glass) * 0.88
    }

    var body: some View {
        GeometryReader { geometry in
            let total = max(geometry.size.height, 1)
            let solid = min(1, solidHeight / total)
            let effectiveStrength = reduceTransparency ? 0 : strength
            let glass = min(1, max(0, effectiveStrength))
            let baseTint = Self.tintOpacity(strength: glass)
            let tint = contrast == .increased ? min(1, baseTint + 0.3) : baseTint
            if #available(macOS 26.0, *) {
                liquidGlass(glass: glass, tint: tint, solid: solid)
            } else {
                legacyGlass(glass: glass, tint: tint, solid: solid)
            }
        }
    }

    /// Liquid Glass tinted from within, so refraction and the rim highlight survive the darkening.
    /// macOS passes clicks through a transparent window's fully clear pixels, and the glass effect's
    /// backdrop doesn't count as painted. This faint fill keeps every pixel of the open panel solid
    /// to the mouse, so clicks never land on the app underneath. Too faint to change the look.
    nonisolated static let clickCatcherOpacity = 0.03

    @available(macOS 26.0, *)
    private func liquidGlass(glass: Double, tint: Double, solid: Double) -> some View {
        ZStack {
            shape.fill(Color.black.opacity(Self.clickCatcherOpacity))
            if glass > 0.01 {
                // macOS redraws glass with a custom path as full-size bitmaps for every frame the panel
                // changes size, over 100 MB per opening. It draws a rounded rectangle on the GPU instead.
                Color.clear
                    .glassEffect(.regular.tint(.black.opacity(tint)), in: UnevenRoundedRectangle(
                        bottomLeadingRadius: outline.bottomRadius,
                        bottomTrailingRadius: outline.bottomRadius,
                        style: .circular
                    ))
                    .padding(.horizontal, outline.inset)
                    .transaction { if outline.overscans { $0.animation = nil } } body: {
                        $0.scaleEffect(outline.overscans ? GlassOutline.overscan : CGSize(width: 1, height: 1), anchor: .top)
                    }
            } else {
                shape.fill(Color.black)
            }
            // Solid black across the camera row, so the notch still reads as one shape.
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: solid),
                    .init(color: .black.opacity(0), location: min(1, solid + 0.22)),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
    }

    private func legacyGlass(glass: Double, tint: Double, solid: Double) -> some View {
            ZStack {
                BehindWindowBlur(material: .fullScreenUI)
                    .opacity(glass)
                Color.black.opacity(1 - glass)
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: solid),
                        .init(color: .black.opacity(min(1, tint + 0.1)), location: min(1, solid + 0.22)),
                        .init(color: .black.opacity(tint), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                // A faint sheen across the glass, like light catching it.
                LinearGradient(
                    colors: [.white.opacity(0.07 * glass), .clear],
                    startPoint: .topLeading,
                    endPoint: .center
                )
                .mask(
                    LinearGradient(
                        stops: [.init(color: .clear, location: solid), .init(color: .black, location: min(1, solid + 0.08))],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
    }
}

/// Translucent glass card used inside the panel.
struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 20
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                Group {
                    if reduceTransparency {
                        shape.fill(Color(white: 0.13))
                    } else {
                        shape.fill(
                            LinearGradient(
                                colors: [MochiFill.secondary, MochiFill.tertiary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            )
            .overlay(shape.strokeBorder(MochiFill.separator, lineWidth: 1))
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 20) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - Liquid Glass controls

/// Groups nearby glass controls so they sample the backdrop together and blend as they move.
struct MochiGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Liquid Glass behind a small control on macOS 26, or the flat fill it replaces on earlier systems
/// and with Reduce Transparency.
struct MochiGlassControlModifier<S: Shape>: ViewModifier {
    let shape: S
    var isHighlighted = false
    var fallback: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .glassEffect(.regular.tint(isHighlighted ? .white.opacity(0.12) : .clear), in: shape)
                .contentShape(shape)
        } else {
            content
                .background(shape.fill(fallback))
                .contentShape(shape)
        }
    }
}

extension View {
    func mochiGlassControl<S: Shape>(in shape: S, highlighted: Bool = false, fallback: Color) -> some View {
        modifier(MochiGlassControlModifier(shape: shape, isHighlighted: highlighted, fallback: fallback))
    }
}
