import Foundation

private final class TasksURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    nonisolated override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    nonisolated override func stopLoading() { }
}

@main
@MainActor
struct TaskChecks {
    static func main() async throws {
        let name = "MochiTaskChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DailyTaskStore(defaults: defaults)
        let now = date("2026-12-08T23:00:00Z")
        let due = now.addingTimeInterval(4 * 3600)
        check(store.add("Timed", dueAt: due, now: now), "add deadline")
        let task = store.activeTasks[0]
        check(task.urgency(at: now) == .fresh, "green more than 3h")
        check(task.urgency(at: due.addingTimeInterval(-10800)) == .approaching, "yellow at 3h")
        check(task.urgency(at: due.addingTimeInterval(-3600)) == .urgent, "red at 1h")
        check(task.urgency(at: due) == .overdue, "overdue at selected instant")
        store.setDeadline(task.id, to: nil)
        check(store.activeTasks[0].urgency(at: .distantFuture) == .unscheduled, "no deadline stays neutral")
        store.setDeadline(task.id, to: due)
        check(DailyTaskStore(defaults: defaults).activeTasks[0].dueAt == due, "deadline edit persists")
        check(!store.add(" \n "), "blank title rejected")

        struct LegacyTask: Codable { let id: UUID; let title: String; let createdAt: Date; let dueAt: Date }
        let legacy = LegacyTask(id: UUID(), title: "Existing midnight task", createdAt: now, dueAt: due)
        let legacyData = try JSONEncoder().encode([legacy])
        defaults.removeObject(forKey: "dailyTasksV2")
        defaults.set(legacyData, forKey: "dailyTasks")
        let legacyStore = DailyTaskStore(defaults: defaults)
        check(legacyStore.activeTasks.first?.id == legacy.id && legacyStore.activeTasks.first?.dueAt == due, "old format migrates without data loss")
        legacyStore.setDeadline(legacy.id, to: nil)
        check(defaults.data(forKey: "dailyTasks") == legacyData, "original snapshot remains available for rollback")
        check(DailyTaskStore(defaults: defaults).activeTasks.first?.dueAt == nil, "new format loads after migration")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        check(DailyTask.defaultDeadline(now: date("2026-03-08T15:00:00Z"), calendar: calendar) == date("2026-03-09T03:59:00Z"), "new task defaults to local EOD across spring DST")
        check(DailyTask.defaultDeadline(now: date("2026-11-01T15:00:00Z"), calendar: calendar) == date("2026-11-02T04:59:00Z"), "new task defaults to local EOD across fall DST")
        check(GoogleTaskImport.deadline(day: "2026-03-08", hour: 18, calendar: calendar) == date("2026-03-08T22:00:00Z"), "DST spring date is not shifted")
        check(GoogleTaskImport.deadline(day: "2026-11-01", hour: 18, calendar: calendar) == date("2026-11-01T23:00:00Z"), "DST fall date is not shifted")
        check(GoogleTaskImport.deadline(day: nil, hour: 18, calendar: calendar) == nil, "undated import stays undated")
        check(GoogleTaskImport.deadline(day: "2026-02-30", hour: 18, calendar: calendar) == nil, "invalid Google date rejected")
        let connection = UUID()
        let snapshot = (1...3).map { item($0) }
        store.mergeGoogle(snapshot, connectionID: connection, defaultHour: 18, calendar: calendar, now: now)
        let first = store.activeTasks.first { $0.google?.taskID == "1" }!
        let second = store.activeTasks.first { $0.google?.taskID == "2" }!
        let third = store.activeTasks.first { $0.google?.taskID == "3" }!
        store.setDeadline(first.id, to: now)
        store.complete(second.id, now: now)
        store.delete(third.id)
        let reload = DailyTaskStore(defaults: defaults)
        reload.mergeGoogle(snapshot, connectionID: connection, defaultHour: 20, calendar: calendar)
        check(reload.activeTasks.filter { $0.google != nil }.count == 1, "refresh deduplicates and preserves dismissal")
        check(reload.activeTasks.first { $0.id == first.id }?.dueAt == now, "custom import time survives refresh")
        check(reload.priorTasks.first?.id == second.id, "local completion survives refresh")
        reload.updateGoogleDefaultHour(10, calendar: calendar)
        check(reload.activeTasks.first { $0.id == first.id }?.dueAt == now, "default time does not replace override")
        reload.mergeGoogle([], connectionID: connection, defaultHour: 18, calendar: calendar)
        check(reload.activeTasks.allSatisfy { $0.google == nil }, "upstream removal retires imported active task")
        check(reload.priorTasks.first?.id == second.id, "history survives upstream removal")
        reload.detachGoogleTasks(connectionID: connection)
        check(reload.priorTasks.first?.google == nil, "disconnect retains local history")
        reload.reopen(second.id)
        check(DailyTaskStore(defaults: defaults).activeTasks.contains { $0.id == second.id }, "reopening task persists")
        check(!reload.priorTasks.contains { $0.id == second.id }, "reopening removes task from history")
        let remoteDone = GoogleTaskImport(listID: "list", listTitle: "My tasks", taskID: "4",
            title: "Done in Google", dueDay: nil, completedAt: now)
        reload.mergeGoogle([remoteDone], connectionID: connection, defaultHour: 18)
        let importedDone = reload.priorTasks.first { $0.google?.taskID == "4" }!
        reload.reopen(importedDone.id)
        let reopenedStore = DailyTaskStore(defaults: defaults)
        reopenedStore.mergeGoogle([remoteDone], connectionID: connection, defaultHour: 18)
        check(reopenedStore.activeTasks.contains { $0.id == importedDone.id }, "Google refresh preserves local reopen")
        reopenedStore.complete(importedDone.id, now: now)
        reopenedStore.mergeGoogle([remoteDone], connectionID: connection, defaultHour: 18)
        check(reopenedStore.priorTasks.contains { $0.id == importedDone.id }, "reopened Google task can be completed again")

        try await apiChecks()
        let client = try GoogleTasksClient.read(Data(#"{"installed":{"client_id":"mochi-test.apps.googleusercontent.com","client_secret":"fixture"}}"#.utf8))
        check(client.clientID == "mochi-test.apps.googleusercontent.com", "desktop OAuth client import")
        do {
            _ = try GoogleTasksClient.read(Data(#"{"web":{"client_id":"wrong.apps.googleusercontent.com"}}"#.utf8))
            fatalError("web OAuth client accepted")
        } catch GoogleTasksError.clientConfiguration { }
        let duplicate = URLComponents(string: "http://127.0.0.1/?state=one&state=two")!
        check(GoogleTasksCallback.callbackValue("state", in: duplicate) == nil, "ambiguous OAuth state rejected")
        try await callbackChecks()
        print("Task checks passed: deadlines, persistence, legacy migration, DST, import merging, pagination, API failures and OAuth callback validation/cancellation.")
    }

    private static func callbackChecks() async throws {
        let receiver = GoogleTasksCallback { url in
            check(url.host == "127.0.0.1" && url.port != nil, "callback uses random loopback port")
            Task {
                do {
                    // A stray callback must not consume the real request.
                    _ = try await URLSession.shared.data(from: URL(string: url.absoluteString + "?state=wrong&code=wrong")!)
                    _ = try await URLSession.shared.data(from: URL(string: url.absoluteString + "?state=expected&code=fixture")!)
                } catch { fatalError("Loopback fixture failed: \(error)") }
            }
            return true
        }
        let result = try await receiver.authorize(state: "expected") { URL(string: $0)! }
        check(result.0 == "fixture", "valid OAuth callback follows rejected state")

        let cancelReceiver = GoogleTasksCallback { _ in true }
        let pending = Task { try await cancelReceiver.authorize(state: "expected") { URL(string: $0)! } }
        pending.cancel()
        do { _ = try await pending.value; fatalError("cancelled callback accepted") }
        catch is CancellationError { }
    }

    private static func apiChecks() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TasksURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); TasksURLProtocol.handler = nil }
        TasksURLProtocol.handler = { request in
            check(request.httpMethod == "GET", "import never writes Google Tasks")
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture", "authorized API request")
            let url = request.url!
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "fields" }?.value
            check(fields != nil && !fields!.contains("notes"), "request only fields needed for task display")
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pageToken" }?.value
            let json: String
            switch (url.path, page) {
            case ("/tasks/v1/users/@me/lists", nil): json = #"{"items":[{"id":"a","title":"Personal"}],"nextPageToken":"lists2"}"#
            case ("/tasks/v1/users/@me/lists", "lists2"): json = #"{"items":[{"id":"b","title":"Work"}]}"#
            case ("/tasks/v1/lists/a/tasks", nil): json = #"{"items":[{"id":"1","title":"Dated","due":"2026-12-09T00:00:00.000Z"}],"nextPageToken":"tasks2"}"#
            case ("/tasks/v1/lists/a/tasks", "tasks2"): json = #"{"items":[{"id":"2","title":"Done","status":"completed","completed":"2026-12-08T15:00:00.123Z"}]}"#
            case ("/tasks/v1/lists/b/tasks", nil): json = #"{"items":[{"id":"1","title":"Undated"}]}"#
            default: fatalError("Unexpected page \(url.path)")
            }
            return (200, Data(json.utf8))
        }
        let snapshot = try await GoogleTasksAPI(session: session).fetch(accessToken: "fixture")
        check(snapshot.count == 3, "all task lists and task pages imported")
        check(snapshot[0].dueDay == "2026-12-09", "Google calendar date retained")
        check(snapshot[1].completedAt != nil, "Google completion imported")
        check(snapshot[2].dueDay == nil, "no invented date for undated Google task")
        TasksURLProtocol.handler = { _ in (401, Data()) }
        do { _ = try await GoogleTasksAPI(session: session).fetch(accessToken: "fixture"); fatalError("401 accepted") }
        catch GoogleTasksError.reconnect { }
        TasksURLProtocol.handler = { request in
            if request.url!.path.hasSuffix("/tasks") { return (503, Data()) }
            return (200, Data(#"{"items":[{"id":"a","title":"Personal"}]}"#.utf8))
        }
        do { _ = try await GoogleTasksAPI(session: session).fetch(accessToken: "fixture"); fatalError("partial snapshot accepted") }
        catch GoogleTasksError.unavailable { }
    }

    nonisolated private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
    private static func item(_ id: Int) -> GoogleTaskImport {
        GoogleTaskImport(listID: "list", listTitle: "My tasks", taskID: "\(id)", title: "Task \(id)", dueDay: "2026-12-09", completedAt: nil)
    }
    private static func date(_ raw: String) -> Date { ISO8601DateFormatter().date(from: raw)! }
}
