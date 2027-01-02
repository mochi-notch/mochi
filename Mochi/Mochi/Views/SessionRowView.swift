import SwiftUI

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
        case .gemini, .t3:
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
