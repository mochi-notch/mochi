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

/// The expanded panel's dark liquid glass: solid black across the camera row so the
/// notch still reads as one shape, then frosted, see-through glass below it.
struct ExpandedGlassBackground: View {
    let solidHeight: CGFloat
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
            ZStack {
                // A light, clear blur so the desktop really shows through at full strength.
                if #available(macOS 26.0, *) {
                    Color.clear
                        .glassEffect(.regular, in: Rectangle())
                        .opacity(glass)
                } else {
                    BehindWindowBlur(material: .fullScreenUI)
                        .opacity(glass)
                }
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
