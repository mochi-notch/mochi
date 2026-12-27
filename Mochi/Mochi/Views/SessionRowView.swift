import SwiftUI

struct SessionRowView: View {
    let session: SessionData
    let title: String
    let isSelected: Bool
    let isHovered: Bool
    let onTap: () -> Void
    let onHover: (Bool) -> Void
    let onDelete: () -> Void

    @State private var isTrashHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                stateIndicator
                    .frame(width: 5, height: 5)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .panelFont(.body, weight: .medium)
                            .foregroundColor(TerminalColors.primaryText)
                            .lineLimit(1)
                            .layoutPriority(1)

                        SessionAccountBadge(session: session)
                    }

                    if let preview = session.activityPreview {
                        Text(preview)
                            .panelFont(.caption)
                            .foregroundColor(TerminalColors.dimmedText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if let contextTokens = session.contextTokens {
                    ContextUsageBar(usage: ContextUsage(usedTokens: contextTokens, windowTokens: session.contextWindowTokens))
                }

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .panelFont(.footnote)
                        .foregroundColor(TerminalColors.dimmedText.opacity(isTrashHovered ? 1 : 0.9))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Remove session"))
                .onHover { isTrashHovered = $0 }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(isSelected || isHovered ? TerminalColors.hoverBackground : Color.clear)
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }

    @ViewBuilder
    private var stateIndicator: some View {
        if session.isProcessing {
            ProcessingSpinner(color: providerAccentColor)
        } else {
            Circle()
                .fill(stateColor)
        }
    }

    private var stateColor: Color {
        providerAccentColor
    }

    private var providerAccentColor: Color {
        session.provider.accentColor
    }
}

/// Where or under which account a session runs, and how many subagents work for it. Empty when there is nothing to tell apart.
struct SessionAccountBadge: View {
    let session: SessionData

    @Environment(\.panelScale) private var panelScale

    private static let horizontalPadding: CGFloat = 5
    private static let verticalPadding: CGFloat = 1
    private static let backgroundOpacity = 0.18

    private var account: (name: String, color: Color)? {
        switch session.provider {
        case .claude:
            let accounts = ClaudeAccountStore.shared
            guard accounts.showsAccountBadges else { return nil }
            return accounts.account(forSessionDirectory: session.claudeConfigDirectory).map { ($0.name, $0.color.color) }
        case .codex:
            let accounts = CodexAccountStore.shared
            // Without a reported home the account would be a guess.
            guard accounts.showsAccountNames, session.codexHome != nil else { return nil }
            return accounts.account(forSession: session).map { ($0.name, $0.color.color) }
        case .gemini:
            return nil
        }
    }

    var body: some View {
        let subagents = SessionStore.shared.subagentCount(for: session)
        if session.remote != nil || account != nil || subagents > 0 {
            HStack(spacing: 6) {
                if let remote = session.remote {
                    // Its account belongs to the other machine, so the machine is what to name.
                    RemoteSessionBadge(remote: remote)
                } else if let account {
                    Text(account.name)
                        .panelFont(.caption, weight: .semibold)
                        .foregroundColor(account.color)
                        .lineLimit(1)
                        .padding(.horizontal, Self.horizontalPadding * panelScale)
                        .padding(.vertical, Self.verticalPadding * panelScale)
                        .background(account.color.opacity(Self.backgroundOpacity), in: Capsule())
                        .fixedSize()
                }
                if subagents > 0 {
                    SubagentCountBadge(count: subagents)
                }
            }
        }
    }
}

private struct SubagentCountBadge: View {
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "person.2.fill")
            Text(verbatim: "\(count)").monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Subagents: \(count)"))
        .help(String(localized: "Subagents: \(count)"))
        .panelFont(.caption, weight: .semibold)
        .foregroundColor(MochiInk.secondary)
        .lineLimit(1)
        .fixedSize()
    }
}

/// The machine a session runs on.
private struct RemoteSessionBadge: View {
    let remote: RemoteSessionInfo

    /// A long server name must not push out the session's title.
    private static let maxNameCharacters = 16

    private var shortName: String {
        remote.serverName.count > Self.maxNameCharacters
            ? "\(remote.serverName.prefix(Self.maxNameCharacters - 1))…" : remote.serverName
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "server.rack")
            Text(verbatim: shortName)
        }
        .help(String(localized: "Running on \(remote.serverName)"))
        .panelFont(.caption, weight: .semibold)
        .foregroundColor(MochiInk.secondary)
        .lineLimit(1)
        .fixedSize()
    }
}
