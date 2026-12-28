import SwiftUI

struct PanelHeaderButton: View {
    static let baseSize: CGFloat = 32

    let sfSymbol: String
    let label: String
    let action: () -> Void
    @Environment(\.panelScale) private var panelScale
    @State private var isHovered = false

    var body: some View {
        let buttonScale: CGFloat = panelScale > 1 ? 17 / 16 : 1
        Button(action: action) {
            Image(systemName: sfSymbol)
                .font(.system(size: 16 * buttonScale, weight: .medium))
                .foregroundColor(isHovered ? MochiInk.primary : MochiInk.secondary)
                .frame(width: Self.baseSize * buttonScale, height: Self.baseSize * buttonScale)
                .mochiGlassControl(
                    in: Circle(),
                    highlighted: isHovered,
                    fallback: isHovered ? TerminalColors.hoverBackground : TerminalColors.subtleBackground
                )
        }
        .buttonStyle(.pressable)
        .animation(MochiMotion.quick, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
