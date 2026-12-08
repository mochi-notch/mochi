import SwiftUI

enum CodexMascot: String, CaseIterable {
    case terminal
    case rocky

    static let preferenceKey = "codexMascot"
    static let defaultChoice: Self = .terminal

    var title: LocalizedStringKey {
        switch self {
        case .terminal: "Terminal Buddy"
        case .rocky: "Rocky"
        }
    }

    var spriteFamily: MochiSpriteFamily {
        self == .terminal ? .terminal : .codex
    }
}

enum CodexAppearance {
    static let colorKey = "codexAccentColor"

    static var accentColor: Color {
        let preference = UserDefaults.standard.string(forKey: colorKey) ?? ""
        return ClaudeAccountColor(rawValue: preference)?.color ?? TerminalColors.codexAccent
    }
}

struct CodexAppearanceSettingsView: View {
    @AppStorage(CodexMascot.preferenceKey) private var mascot = CodexMascot.defaultChoice
    @AppStorage(CodexAppearance.colorKey) private var accent = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Codex").panelFont(.title, weight: .semibold)
            Text("Accent color").panelFont(.footnote, weight: .medium)
            HStack(spacing: 9) {
                swatch("", name: String(localized: "Default"), color: TerminalColors.codexAccent)
                ForEach(ClaudeAccountColor.allCases, id: \.self) { option in
                    swatch(option.rawValue, name: option.displayName, color: option.color)
                }
            }
            Text("Mascot").panelFont(.footnote, weight: .medium)
            CodexPetPickerView()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func swatch(_ value: String, name: String, color: Color) -> some View {
        Button {
            accent = value
        } label: {
            Circle().fill(color)
                .frame(width: 17, height: 17)
                .overlay {
                    if accent == value {
                        Circle().strokeBorder(.white, lineWidth: 2)
                    }
                }
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(accent == value ? .isSelected : [])
    }
}
