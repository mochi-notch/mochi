import Foundation

struct GoogleTaskImport: Equatable {
    let listID: String
    let listTitle: String
    let taskID: String
    let title: String
    let dueDay: String?
    let completedAt: Date?

    func deadline(hour: Int, calendar: Calendar) -> Date? {
        Self.deadline(day: dueDay, hour: hour, calendar: calendar)
    }

    // Google's RFC3339 value encodes a calendar date, not an instant. Converting it
    // from UTC to local time first would move tasks to the previous day in the US.
    static func deadline(day: String?, hour: Int, calendar: Calendar) -> Date? {
        guard let day else { return nil }
        let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (0...23).contains(hour),
              let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              calendar.component(.year, from: start) == parts[0],
              calendar.component(.month, from: start) == parts[1],
              calendar.component(.day, from: start) == parts[2] else { return nil }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start)
    }
}

enum GoogleTasksError: LocalizedError {
    case clientConfiguration, signIn, cancelled, timeout, keychain, reconnect, unavailable, rateLimited, invalidResponse

    var errorDescription: String? {
        switch self {
        case .clientConfiguration: "Choose a Google OAuth client JSON for a Desktop app. Enable the Google Tasks API in that project first."
        case .signIn: "Google sign-in was not completed. Please try connecting again."
        case .cancelled: "Google sign-in cancelled."
        case .timeout: "Google sign-in timed out. Please try again."
        case .keychain: "Mochi couldn’t save the Google connection in Keychain. Your existing tasks are unchanged."
        case .reconnect: "Google access expired or was revoked. Reconnect to refresh your tasks."
        case .unavailable: "Couldn’t reach Google Tasks. Your saved tasks are still available. Check your connection and that the Google Tasks API is enabled."
        case .rateLimited: "Google Tasks is temporarily limiting requests. Try again later."
        case .invalidResponse: "Google Tasks returned an unexpected response. Your saved tasks are unchanged."
        }
    }
}

struct GoogleTasksAPI {
    var session: URLSession = .shared

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]?
        let nextPageToken: String?
    }
    private struct TaskList: Decodable { let id: String; let title: String }
    private struct RemoteTask: Decodable {
        let id: String
        let title: String?
        let due: String?
        let status: String?
        let completed: String?
        let deleted: Bool?
    }

    func fetch(accessToken: String) async throws -> [GoogleTaskImport] {
        let lists: [TaskList] = try await pages(path: "users/@me/lists", token: accessToken,
            query: [URLQueryItem(name: "maxResults", value: "1000"),
                    URLQueryItem(name: "fields", value: "items(id,title),nextPageToken")])
        var snapshot: [GoogleTaskImport] = []
        for list in lists {
            try Task.checkCancellation()
            let path = URL(string: "https://tasks.googleapis.com/tasks/v1/lists")!
                .appendingPathComponent(list.id).appendingPathComponent("tasks")
            let tasks: [RemoteTask] = try await pages(url: path, token: accessToken, query: [
                URLQueryItem(name: "maxResults", value: "100"),
                URLQueryItem(name: "fields", value: "items(id,title,due,status,completed,deleted),nextPageToken"),
                URLQueryItem(name: "showCompleted", value: "true"),
                URLQueryItem(name: "showHidden", value: "true"),
                URLQueryItem(name: "showAssigned", value: "true")
            ])
            for task in tasks where task.deleted != true {
                let completed: Date?
                if task.status == "completed" {
                    guard let raw = task.completed, let date = Self.parseTimestamp(raw) else {
                        throw GoogleTasksError.invalidResponse
                    }
                    completed = date
                } else { completed = nil }
                snapshot.append(GoogleTaskImport(listID: list.id, listTitle: list.title, taskID: task.id,
                    title: task.title ?? "", dueDay: task.due.map { String($0.prefix(10)) }, completedAt: completed))
            }
        }
        return snapshot
    }

    private func pages<T: Decodable>(path: String, token: String, query: [URLQueryItem]) async throws -> [T] {
        try await pages(url: URL(string: "https://tasks.googleapis.com/tasks/v1/\(path)")!, token: token, query: query)
    }

    private func pages<T: Decodable>(url: URL, token: String, query: [URLQueryItem]) async throws -> [T] {
        var result: [T] = []
        var next: String?
        var seenPages: Set<String> = []
        repeat {
            try Task.checkCancellation()
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = query + (next.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var request = URLRequest(url: components.url!)
            request.timeoutInterval = 30
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GoogleTasksError.invalidResponse }
            switch http.statusCode {
            case 200: break
            case 401: throw GoogleTasksError.reconnect
            case 429: throw GoogleTasksError.rateLimited
            default: throw GoogleTasksError.unavailable
            }
            let page: Page<T>
            do { page = try JSONDecoder().decode(Page<T>.self, from: data) }
            catch { throw GoogleTasksError.invalidResponse }
            result += page.items ?? []
            next = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
            if let next, !seenPages.insert(next).inserted { throw GoogleTasksError.invalidResponse }
        } while next != nil
        return result
    }

    private static func parseTimestamp(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}
