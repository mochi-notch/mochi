import Foundation

nonisolated struct ProviderSessionKey: Hashable, Sendable {
    let provider: AgentProvider
    let rawSessionId: String

    nonisolated init(provider: AgentProvider, rawSessionId: String) {
        self.provider = provider
        self.rawSessionId = rawSessionId
    }

    nonisolated init?(stableId: String) {
        guard let separatorIndex = stableId.firstIndex(of: ":") else { return nil }

        let providerRawValue = String(stableId[..<separatorIndex])
        let rawSessionId = String(stableId[stableId.index(after: separatorIndex)...])
        guard let provider = AgentProvider(rawValue: providerRawValue), !rawSessionId.isEmpty else { return nil }

        self.init(provider: provider, rawSessionId: rawSessionId)
    }

    /// Starts the raw ID of every session on another machine's T3 Code server.
    nonisolated static let remotePrefix = "t3:remote:"

    /// Whether the session runs on another machine, so nothing on this Mac belongs to it.
    nonisolated var isRemote: Bool { rawSessionId.hasPrefix(Self.remotePrefix) }

    nonisolated var stableId: String {
        "\(provider.rawValue):\(rawSessionId)"
    }
}
