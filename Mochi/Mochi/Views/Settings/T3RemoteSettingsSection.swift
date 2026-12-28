import SwiftUI

/// Connects Mochi to T3 Code on other machines, so their threads show up too.
struct T3RemoteSettingsSection: View {
    private let store = T3RemoteStore.shared
    @State private var pairing: Pairing?

    /// What the connect sheet starts with.
    private struct Pairing: Identifiable {
        let id = UUID()
        var name: String?
        var address = ""
    }

    var body: some View {
        Section {
            ForEach(store.servers) { server in
                row(name: server.name, address: server.address) {
                    statusLabel(store.statuses[server.id] ?? .connecting)
                    if store.statuses[server.id] == .needsPairing {
                        Button("Connect…") { pairing = Pairing(name: server.name, address: server.address.absoluteString) }
                    }
                    Button("Remove") { store.remove(server.id) }
                }
            }
            ForEach(store.suggestions) { environment in
                row(name: environment.name, address: environment.address) {
                    Button("Connect…") { pairing = Pairing(name: environment.name, address: environment.address.absoluteString) }
                }
            }
            Button("Add Server…") { pairing = Pairing() }
        } header: {
            Text("T3 Code servers")
        } footer: {
            Text("Shows chats and subagents running on other machines. Mochi can only read their status.")
        }
        .task { await store.refreshSuggestions() }
        .sheet(item: $pairing) { T3RemotePairingSheet(serverName: $0.name, address: $0.address) }
    }

    private func row(name: String, address: URL, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "server.rack").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                Text(verbatim: address.absoluteString).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }

    private func statusLabel(_ status: T3RemoteStore.Status) -> some View {
        let (text, color): (String, Color) = switch status {
        case .connecting: (String(localized: "Checking…"), Color(nsColor: .secondaryLabelColor))
        case .connected: (String(localized: "Connected"), TerminalColors.green)
        case .unreachable: (String(localized: "Can’t reach server"), TerminalColors.amber)
        case .needsPairing: (String(localized: "Access ended"), TerminalColors.red)
        }
        return Text(text).font(.caption).foregroundStyle(color)
    }
}

private struct T3RemotePairingSheet: View {
    let serverName: String?
    @State var address: String
    @State private var link = ""
    @State private var isConnecting = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    /// T3 Code on a server isn't always on the PATH, so this also looks where T3 installs itself.
    private static let command = "\"$(command -v t3 || ls -t ~/.t3/bin/t3 ~/.t3/runtime/versions/*/t3 2>/dev/null | head -1)\""
        + " auth pairing create --scope orchestration:read --base-url http://127.0.0.1:3773"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(serverName.map { String(localized: "Connect to \($0)") } ?? String(localized: "Connect to a T3 Code server"))
                .font(.headline)
            Text("Run this on the server, then paste the link it prints. The link works once and expires after a few minutes.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text(verbatim: Self.command)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.command, forType: .string)
                }
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            SecureField("Pairing link", text: $link)
            TextField("Address from this Mac", text: $address, prompt: Text(verbatim: "http://127.0.0.1:3773"))
            if let error {
                Text(error).font(.callout).foregroundStyle(TerminalColors.red)
            }
            HStack {
                Spacer()
                if isConnecting { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isConnecting || link.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 440)
    }

    private func connect() {
        isConnecting = true
        error = nil
        Task {
            defer { isConnecting = false }
            do {
                try await T3RemoteStore.shared.connect(linkText: link, addressText: address)
                dismiss()
            } catch {
                self.error = Self.message(for: error)
            }
        }
    }

    private static func message(for error: Error) -> String {
        switch error as? T3RemoteError {
        case .invalidLink: String(localized: "That doesn’t look like a T3 Code pairing link.")
        case .notAuthorized: String(localized: "The server didn’t accept this link. It may have expired or been used already.")
        case .unreachable: String(localized: "Mochi can’t reach this server at that address.")
        case .savedServersUnreadable: String(localized: "Mochi can’t read the servers you connected before. Try again and allow Keychain access when asked.")
        case .unexpectedResponse, nil: String(localized: "This server isn’t a T3 Code version Mochi can read.")
        }
    }
}
