import AppKit
import CryptoKit
import Foundation
import Network

struct GoogleTasksClient: Codable {
    let clientID: String
    let clientSecret: String?

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id", clientSecret = "client_secret"
    }

    static func read(_ data: Data) throws -> Self {
        struct File: Decodable { let installed: GoogleTasksClient }
        guard data.count < 65_536, let client = try? JSONDecoder().decode(File.self, from: data).installed,
              client.clientID.hasSuffix(".apps.googleusercontent.com"),
              !client.clientID.contains(where: \.isWhitespace) else { throw GoogleTasksError.clientConfiguration }
        return client
    }
}

struct GoogleTasksConnection: Codable {
    let id: UUID
    let client: GoogleTasksClient
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

@MainActor
enum GoogleTasksOAuth {
    static let scope = "https://www.googleapis.com/auth/tasks.readonly"

    static func connect(client: GoogleTasksClient) async throws -> GoogleTasksConnection {
        let verifier = randomValue()
        let state = randomValue()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let receiver = GoogleTasksCallback()
        let (code, redirect) = try await receiver.authorize(state: state) { redirect in
            var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            url.queryItems = [
                URLQueryItem(name: "client_id", value: client.clientID),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: scope),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent select_account"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: state)
            ]
            return url.url!
        }
        let token = try await exchange(client: client, fields: ["code": code,
            "redirect_uri": redirect, "code_verifier": verifier, "grant_type": "authorization_code"])
        guard let refresh = token.refresh_token, !refresh.isEmpty else { throw GoogleTasksError.signIn }
        return GoogleTasksConnection(id: UUID(), client: client, accessToken: token.access_token,
            refreshToken: refresh, expiresAt: Date().addingTimeInterval(token.expires_in))
    }

    static func refresh(_ connection: GoogleTasksConnection) async throws -> GoogleTasksConnection {
        let token = try await exchange(client: connection.client,
            fields: ["refresh_token": connection.refreshToken, "grant_type": "refresh_token"])
        var updated = connection
        updated.accessToken = token.access_token
        updated.refreshToken = token.refresh_token ?? connection.refreshToken
        updated.expiresAt = Date().addingTimeInterval(token.expires_in)
        return updated
    }

    private struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: TimeInterval
        let scope: String?
    }

    private static func exchange(client: GoogleTasksClient, fields: [String: String]) async throws -> Token {
        var fields = fields
        fields["client_id"] = client.clientID
        fields["client_secret"] = client.clientSecret
        var form = URLComponents()
        form.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleTasksError.invalidResponse }
        guard http.statusCode == 200 else {
            if http.statusCode == 400 || http.statusCode == 401 { throw GoogleTasksError.reconnect }
            throw GoogleTasksError.unavailable
        }
        guard let token = try? JSONDecoder().decode(Token.self, from: data), !token.access_token.isEmpty,
              token.expires_in > 0 else { throw GoogleTasksError.invalidResponse }
        if let granted = token.scope, !granted.split(separator: " ").contains(Substring(scope)) {
            throw GoogleTasksError.signIn
        }
        return token
    }

    private static func randomValue() -> String {
        // SystemRandomNumberGenerator uses the operating system's secure random source.
        var random = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Receives the desktop OAuth redirect on a random, IPv4 loopback-only port.
/// Unrelated or invalid callbacks do not consume the pending authorization.
@MainActor
final class GoogleTasksCallback {
    private let openURL: (URL) -> Bool
    private var listener: NWListener?
    private var continuation: CheckedContinuation<(String, String), Error>?
    private var timeout: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openURL = openURL
    }

    func authorize(state: String, makeURL: @escaping (String) -> URL) async throws -> (String, String) {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                do {
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                    let listener = try NWListener(using: parameters)
                    self.listener = listener
                    // Network requires a connection handler before start(), even
                    // though the assigned port is only available once ready.
                    listener.newConnectionHandler = { [weak self, weak listener] connection in
                        Task { @MainActor in
                            guard let self, let port = listener?.port else { connection.cancel(); return }
                            self.receive(connection, state: state, redirect: "http://127.0.0.1:\(port.rawValue)/")
                        }
                    }
                    listener.stateUpdateHandler = { [weak self, weak listener] status in
                        Task { @MainActor in
                            guard let self, self.continuation != nil else { return }
                            switch status {
                            case .ready:
                                guard let port = listener?.port else { self.finish(.failure(GoogleTasksError.signIn)); return }
                                let redirect = "http://127.0.0.1:\(port.rawValue)/"
                                if !self.openURL(makeURL(redirect)) { self.finish(.failure(GoogleTasksError.signIn)) }
                            case .failed: self.finish(.failure(GoogleTasksError.signIn))
                            default: break
                            }
                        }
                    }
                    listener.start(queue: .main)
                    timeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(180)) } catch { return }
                        self?.finish(.failure(GoogleTasksError.timeout))
                    }
                } catch { finish(.failure(GoogleTasksError.signIn)) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func receive(_ connection: NWConnection, state: String, redirect: String) {
        guard continuation != nil, connections.count < 8 else { connection.cancel(); return }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        read(connection, data: Data(), state: state, redirect: redirect)
    }

    private func read(_ connection: NWConnection, data: Data, state: String, redirect: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, done, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                var data = data
                if let chunk { data.append(chunk) }
                guard data.count <= 16_384, error == nil else { self.close(connection); return }
                guard let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") else {
                    if done { self.close(connection) }
                    else { self.read(connection, data: data, state: state, redirect: redirect) }
                    return
                }
                let line = text.components(separatedBy: "\r\n")[0].split(separator: " ")
                guard line.count == 3, line[0] == "GET", line[1].hasPrefix("/?"),
                      let components = URLComponents(string: "http://127.0.0.1\(line[1])"),
                      Self.callbackValue("state", in: components) == state else {
                    self.respond(connection, message: "Invalid callback. Return to Google sign-in.")
                    return
                }
                let code = Self.callbackValue("code", in: components)
                let success = code?.isEmpty == false && Self.callbackValue("error", in: components) == nil
                self.respond(connection, message: success ? "Connected to Mochi. You can close this tab." : "Sign-in wasn’t completed. You can close this tab.") {
                    self.finish(success ? .success((code!, redirect)) : .failure(GoogleTasksError.signIn))
                }
            }
        }
    }

    static func callbackValue(_ name: String, in components: URLComponents) -> String? {
        let values = components.queryItems?.filter { $0.name == name } ?? []
        return values.count == 1 ? values.first?.value : nil
    }

    private func respond(_ connection: NWConnection, message: String, completion: (() -> Void)? = nil) {
        let body = "<!doctype html><meta charset=utf-8><title>Mochi</title><p>\(message)</p>"
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(connection); completion?() }
        })
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func finish(_ result: Result<(String, String), Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel(); timeout = nil
        listener?.cancel(); listener = nil
        connections.values.forEach { $0.cancel() }; connections.removeAll()
        continuation.resume(with: result)
    }
}
