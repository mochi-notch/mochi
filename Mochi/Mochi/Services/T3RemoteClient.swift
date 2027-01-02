import CryptoKit
import Foundation

/// A T3 Code server on another machine that Mochi may read thread status from.
nonisolated struct T3RemoteServer: Codable, Equatable, Identifiable, Sendable {
    /// T3's own ID for the environment.
    let id: String
    var name: String
    var address: URL
    var accessToken: String
    var expiresAt: Date
    /// The private key the token is tied to; the token is useless without it.
    var key: Data
}

nonisolated enum T3RemoteError: Error, Equatable {
    case invalidLink
    case unreachable
    /// The server no longer accepts this Mac, or the pairing link was used or has expired.
    case notAuthorized
    case unexpectedResponse
    /// Saving another server now would erase the ones already connected.
    case savedServersUnreadable
}

/// What a pairing link (`https://host/pair#token=…`) or a bare code says.
nonisolated struct T3PairingLink: Equatable, Sendable {
    let address: URL?
    let code: String

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.contains("://") else {
            guard trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.~".contains($0)) }) else { return nil }
            address = nil
            code = trimmed
            return
        }
        guard let components = URLComponents(string: trimmed),
              let address = Self.address(from: trimmed) else { return nil }
        var fragment = URLComponents()
        fragment.percentEncodedQuery = components.percentEncodedFragment
        guard let token = fragment.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else { return nil }
        self.address = address
        code = token
    }

    /// Scheme, host and port only.
    static func address(from text: String) -> URL? {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        var address = URLComponents()
        address.scheme = scheme
        address.host = host
        address.port = components.port
        return address.url
    }
}

/// Talks to T3 Code's HTTP API with a token that can only read threads.
nonisolated struct T3RemoteClient: Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let readScope = "orchestration:read"
    private static let accessTokenType = "urn:ietf:params:oauth:token-type:access_token"
    private static let pairingTokenType = "urn:t3:params:oauth:token-type:environment-bootstrap"
    /// T3 Code refuses thread reads that don't name the protocol they expect.
    private static let protocolVersion = "2"
    private static let timeout: TimeInterval = 10

    private let send: Send

    init(send: @escaping Send = Self.defaultSend) {
        self.send = send
    }

    /// Trades a pairing code for read-only access, whatever else the code would allow.
    func pair(address: URL, code: String, now: Date = Date()) async throws -> T3RemoteServer {
        let environment: Environment = try await decoded(URLRequest(url: address.appending(path: ".well-known/t3/environment")))
        let key = P256.Signing.PrivateKey()
        let token = try await requestToken(address: address, key: key, form: [
            ("subject_token", code),
            ("subject_token_type", Self.pairingTokenType),
            ("scope", Self.readScope),
            ("client_label", "Mochi"),
            ("client_device_type", "desktop"),
            ("client_os", "macOS"),
        ], now: now)
        return T3RemoteServer(
            id: environment.environmentId,
            name: environment.label,
            address: address,
            accessToken: token.access_token,
            expiresAt: now.addingTimeInterval(token.expires_in),
            key: key.rawRepresentation
        )
    }

    func renew(_ server: T3RemoteServer, now: Date = Date()) async throws -> T3RemoteServer {
        let key = try P256.Signing.PrivateKey(rawRepresentation: server.key)
        let token = try await requestToken(address: server.address, key: key, form: [
            ("subject_token", server.accessToken),
            ("subject_token_type", Self.accessTokenType),
        ], now: now)
        var renewed = server
        renewed.accessToken = token.access_token
        renewed.expiresAt = now.addingTimeInterval(token.expires_in)
        return renewed
    }

    func threads(on server: T3RemoteServer, now: Date = Date()) async throws -> T3RemoteThreadList {
        let key = try P256.Signing.PrivateKey(rawRepresentation: server.key)
        let url = server.address.appending(path: "api/orchestration/shell")
        // Leaves out finished subagents and old settled threads, which Mochi would not show.
        var request = URLRequest(url: url.appending(queryItems: [
            URLQueryItem(name: "omitIdleSubagents", value: "1"),
            URLQueryItem(name: "omitOlderSettled", value: "1"),
        ]))
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "x-t3-orchestration-protocol")
        request.setValue("DPoP \(server.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(
            try Self.proof(key: key, method: "GET", url: url, accessToken: server.accessToken, now: now),
            forHTTPHeaderField: "DPoP"
        )
        let snapshot: Snapshot = try await decoded(request)
        let unreadable = snapshot.threads.filter { $0.value == nil }
        return T3RemoteThreadList(
            threads: snapshot.threads.compactMap(\.value),
            unreadableIDs: Set(unreadable.compactMap(\.id)),
            hasUnknownThreads: unreadable.contains { $0.id == nil }
        )
    }

    // MARK: Requests

    private struct Environment: Decodable {
        let environmentId: String
        let label: String
    }

    private struct Token: Decodable {
        let access_token: String
        let expires_in: TimeInterval
    }

    private struct Snapshot: Decodable {
        /// One thread Mochi can't read must not hide the others.
        struct Element: Decodable {
            private struct Identity: Decodable { let id: String }

            let value: T3RemoteThread?
            let id: String?

            init(from decoder: Decoder) throws {
                value = try? T3RemoteThread(from: decoder)
                id = value?.id ?? (try? Identity(from: decoder))?.id
            }
        }
        let threads: [Element]
    }

    private func requestToken(
        address: URL,
        key: P256.Signing.PrivateKey,
        form: [(String, String)],
        now: Date
    ) async throws -> Token {
        let url = address.appending(path: "oauth/token")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(try Self.proof(key: key, method: "POST", url: url, accessToken: nil, now: now), forHTTPHeaderField: "DPoP")
        let fields = [
            ("grant_type", "urn:ietf:params:oauth:grant-type:token-exchange"),
            ("requested_token_type", Self.accessTokenType),
        ] + form
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~")
        request.httpBody = Data(fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }.joined(separator: "&").utf8)
        return try await decoded(request)
    }

    private func decoded<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        var request = request
        request.timeoutInterval = Self.timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data, response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            throw T3RemoteError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw T3RemoteError.unexpectedResponse }
        switch status {
        case 200: break
        case 401, 403: throw T3RemoteError.notAuthorized
        // Asking for a token gets this when the link doesn't allow reading threads.
        case 400 where request.httpMethod == "POST": throw T3RemoteError.notAuthorized
        case 500...: throw T3RemoteError.unreachable
        default: throw T3RemoteError.unexpectedResponse
        }
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw T3RemoteError.unexpectedResponse }
        return value
    }

    // MARK: Proof of possession (RFC 9449)

    static func proof(
        key: P256.Signing.PrivateKey,
        method: String,
        url: URL,
        accessToken: String?,
        now: Date
    ) throws -> String {
        let point = key.publicKey.rawRepresentation
        let header: [String: Any] = [
            "typ": "dpop+jwt",
            "alg": "ES256",
            "jwk": [
                "kty": "EC", "crv": "P-256",
                "x": base64URL(point.prefix(32)), "y": base64URL(point.suffix(32)),
            ],
        ]
        var claims: [String: Any] = [
            "htm": method,
            "htu": url.absoluteString,
            "iat": Int(now.timeIntervalSince1970),
            "jti": UUID().uuidString,
        ]
        if let accessToken { claims["ath"] = base64URL(Data(SHA256.hash(data: Data(accessToken.utf8)))) }
        let signed = try [header, claims]
            .map { base64URL(try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes])) }
            .joined(separator: ".")
        return "\(signed).\(base64URL(try key.signature(for: Data(signed.utf8)).rawRepresentation))"
    }

    private static func base64URL(_ data: some DataProtocol) -> String {
        Data(data).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Transport

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }()

    /// A redirect would carry the token to an address the user never entered.
    private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    private static let defaultSend: Send = { try await session.data(for: $0) }
}

/// A server's threads, and which ones it listed in a way Mochi can't read.
nonisolated struct T3RemoteThreadList: Sendable {
    let threads: [T3RemoteThread]
    let unreadableIDs: Set<String>
    /// Some of them didn't even have an ID.
    let hasUnknownThreads: Bool
}

/// The parts of T3 Code's thread summary Mochi shows.
nonisolated struct T3RemoteThread: Decodable, Equatable, Sendable {
    struct Lineage: Decodable, Equatable, Sendable {
        let parentThreadId: String?
        let rootThreadId: String?
        let relationshipToParent: String?
        let sideChat: Bool?
        let workflowStep: Bool?
    }

    struct PendingRequest: Decodable, Equatable, Sendable {
        let id: String
        let kind: String
    }

    struct Message: Decodable, Equatable, Sendable {
        let id: String
        let role: String
        let text: String
    }

    struct ModelSelection: Decodable, Equatable, Sendable {
        let model: String?
    }

    struct Present: Decodable, Equatable, Sendable {
        init(from decoder: Decoder) throws {}
    }

    let id: String
    let title: String
    let providerInstanceId: String
    let modelSelection: ModelSelection?
    let runtimeMode: String?
    let interactionMode: String?
    let worktreePath: String?
    let lineage: Lineage
    let delegatedFrom: Present?
    let activeRunId: String?
    let latestRunId: String?
    let latestRunRequestedAt: String?
    let latestRunStartedAt: String?
    let latestRunCompletedAt: String?
    let activityRunStartedAt: String?
    let activityRunStatus: String?
    let status: String
    let pendingRuntimeRequest: PendingRequest?
    let latestVisibleMessage: Message?
    let pendingBackgroundTasks: [Present]?
    let settledOverride: String?
    let archivedAt: String?
    let updatedAt: String?

    private static let liveStatuses: Set<String> = ["preparing", "queued", "starting", "pending", "running", "waiting"]

    /// Working for another chat, on the same machine or on the one that handed it over.
    var isSubagent: Bool { lineage.relationshipToParent == "subagent" || delegatedFrom != nil }

    /// The status to show: a chat whose background work goes on is still running.
    var effectiveStatus: String {
        if let activityRunStatus { return activityRunStatus }
        if !Self.liveStatuses.contains(status), pendingBackgroundTasks?.isEmpty == false { return "running" }
        return status
    }

    var isLive: Bool { pendingRuntimeRequest != nil || Self.liveStatuses.contains(effectiveStatus) }

    /// Side chats and workflow steps stay out, like on this Mac. Subagents leave when they finish.
    var isShown: Bool {
        lineage.sideChat != true && lineage.workflowStep != true
            && archivedAt == nil && settledOverride != "settled"
            && (isLive || !isSubagent)
    }

    var provider: AgentProvider? {
        // The summary has no driver, so a custom instance ("codex_business") goes by its name. The model is only
        // the last resort: Grok Build and others can run another company's.
        if let known = T3CodeProviderMapper.provider(instanceId: providerInstanceId) { return known }
        let instance = providerInstanceId.lowercased()
        if instance.hasPrefix("codex") { return .codex }
        if instance.hasPrefix("claude") { return .claude }
        if instance.hasPrefix("antigravity") { return .gemini }
        guard let model = modelSelection?.model?.lowercased() else { return nil }
        if model.hasPrefix("gpt") { return .codex }
        if model.hasPrefix("claude") { return .claude }
        return model.hasPrefix("gemini") ? .gemini : nil
    }

    /// The first line of the newest message, shortened.
    var preview: String? {
        latestVisibleMessage?.text
            .split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.prefix(80)) }
    }

    var turnStartedAt: Date? {
        T3RemoteThread.date(activityRunStartedAt) ?? T3RemoteThread.date(latestRunStartedAt)
    }

    func snapshot() -> T3CodeThreadSnapshot? {
        guard let provider else { return nil }
        let reply = latestVisibleMessage.flatMap { $0.role == "assistant" ? $0 : nil }
        return T3CodeThreadSnapshot(
            threadId: id,
            nativeThreadId: nil,
            provider: provider,
            title: title,
            // The folder is on the other machine. Its name alone can't match one on this Mac.
            cwd: worktreePath.map { ($0 as NSString).lastPathComponent } ?? "",
            runtimeMode: runtimeMode,
            interactionMode: interactionMode,
            providerSessionStatus: "ready",
            runId: activeRunId ?? latestRunId,
            runStatus: effectiveStatus,
            runRequestedAt: Self.date(latestRunRequestedAt),
            runStartedAt: turnStartedAt,
            runCompletedAt: Self.date(latestRunCompletedAt),
            pendingRequestId: pendingRuntimeRequest?.id,
            pendingRequestKind: pendingRuntimeRequest?.kind,
            userPrompt: nil,
            assistantMessageId: reply?.id,
            assistantMessage: reply?.text,
            toolItems: [],
            updatedAt: Self.date(updatedAt),
            providerInstanceId: providerInstanceId,
            isSubagent: isSubagent,
            parentThreadId: lineage.parentThreadId,
            rootThreadId: lineage.rootThreadId
        )
    }

    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}
