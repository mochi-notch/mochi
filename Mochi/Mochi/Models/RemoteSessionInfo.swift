import Foundation

/// What Mochi knows about a session that runs on another machine.
nonisolated struct RemoteSessionInfo: Equatable, Sendable {
    let serverId: String
    let serverName: String
    var isSubagent = false
    /// The chat a subagent works for, when Mochi knows it.
    var parentKey: ProviderSessionKey?
    var preview: String?
    var turnStartedAt: Date?
}
