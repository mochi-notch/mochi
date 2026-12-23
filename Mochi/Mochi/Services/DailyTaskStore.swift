import Combine
import Foundation
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "DailyTaskStore")

struct DailyTask: Identifiable, Codable, Equatable {
    enum Urgency {
        case unscheduled, fresh, approaching, urgent, overdue
    }

    struct GoogleSource: Codable, Equatable {
        enum CompletionOverride: String, Codable { case completed, incomplete }
        let connectionID: UUID
        let listID: String
        let taskID: String
        var listTitle: String
        var dueDay: String?
        var deadlineOverridden: Bool
        var completionOverride: CompletionOverride?

        var key: String { "\(connectionID.uuidString)/\(listID)/\(taskID)" }
    }

    let id: UUID
    var title: String
    let createdAt: Date
    var dueAt: Date?
    var completedAt: Date?
    var google: GoogleSource?

    static func defaultDeadline(now: Date = .now, calendar: Calendar = .autoupdatingCurrent) -> Date {
        (calendar.dateInterval(of: .day, for: now)?.end ?? now).addingTimeInterval(-60)
    }

    func urgency(at date: Date) -> Urgency {
        guard let dueAt else { return .unscheduled }
        guard date < dueAt else { return .overdue }
        let remaining = dueAt.timeIntervalSince(date)
        if remaining <= 60 * 60 { return .urgent }
        if remaining <= 3 * 60 * 60 { return .approaching }
        return .fresh
    }
}

@MainActor
final class DailyTaskStore: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    struct CompletedDay: Identifiable {
        let date: Date
        var tasks: [DailyTask]

        var id: Date { date }
    }

    static let shared = DailyTaskStore()
    // Keep the original snapshot for rollback: older builds cannot decode tasks
    // without deadlines. All subsequent changes use the versioned format.
    private static let storageKey = "dailyTasksV2"
    /// Saved tasks this version couldn't read, kept because the next save replaces the original.
    private static let unreadableKey = "dailyTasksV2.unreadable"

    private let defaults: UserDefaults
    private var dismissedGoogleTasks: Set<String>
    @Published private var tasks: [DailyTask]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        dismissedGoogleTasks = Set(defaults.stringArray(forKey: "dismissedGoogleTasks") ?? [])
        tasks = (defaults.data(forKey: Self.storageKey) ?? defaults.data(forKey: "dailyTasks"))
            .flatMap { try? JSONDecoder().decode([DailyTask].self, from: $0) } ?? []
        keepUnreadableTasks()
    }

    private func keepUnreadableTasks() {
        guard let data = defaults.data(forKey: Self.storageKey),
              (try? JSONDecoder().decode([DailyTask].self, from: data)) == nil else { return }
        logger.error("Saved tasks could not be read; keeping a copy")
        guard defaults.object(forKey: Self.unreadableKey) == nil else { return }
        defaults.set(data, forKey: Self.unreadableKey)
    }

    // Unscheduled tasks follow tasks with deadlines; overdue tasks stay visible.
    var activeTasks: [DailyTask] {
        tasks.filter { $0.completedAt == nil }.sorted { first, second in
            if first.dueAt != second.dueAt { return (first.dueAt ?? .distantFuture) < (second.dueAt ?? .distantFuture) }
            return first.createdAt < second.createdAt
        }
    }

    var priorTasks: [DailyTask] {
        tasks.filter { $0.completedAt != nil }.sorted {
            ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast)
        }
    }

    func priorTaskDays(calendar: Calendar = .autoupdatingCurrent) -> [CompletedDay] {
        var days: [CompletedDay] = []
        for task in priorTasks {
            guard let completedAt = task.completedAt else { continue }
            let date = calendar.startOfDay(for: completedAt)
            if days.last?.date == date {
                days[days.count - 1].tasks.append(task)
            } else {
                days.append(CompletedDay(date: date, tasks: [task]))
            }
        }
        return days
    }

    @discardableResult
    func add(_ title: String, dueAt: Date? = nil, now: Date = .now) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        return save(tasks + [DailyTask(id: UUID(), title: title, createdAt: now, dueAt: dueAt)])
    }

    func setDeadline(_ id: UUID, to date: Date?) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var updated = tasks
        updated[index].dueAt = date
        updated[index].google?.deadlineOverridden = true
        save(updated)
    }

    /// Import is read-only: completion, dismissal and time overrides belong to Mochi.
    /// Apply only a complete snapshot, so a failed page never removes cached tasks.
    func mergeGoogle(_ incoming: [GoogleTaskImport], connectionID: UUID, defaultHour: Int,
                     calendar: Calendar = .autoupdatingCurrent, now: Date = .now) {
        let existing = Dictionary(uniqueKeysWithValues: tasks.compactMap { task in
            task.google.map { ($0.key, task) }
        })
        var imported: [DailyTask] = []
        var seen: Set<String> = []
        for item in incoming {
            let source = DailyTask.GoogleSource(connectionID: connectionID, listID: item.listID,
                taskID: item.taskID, listTitle: item.listTitle, dueDay: item.dueDay, deadlineOverridden: false)
            guard seen.insert(source.key).inserted, !dismissedGoogleTasks.contains(source.key),
                  !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let old = existing[source.key]
            var task = old ?? DailyTask(id: UUID(), title: item.title, createdAt: now, dueAt: nil)
            var updatedSource = source
            updatedSource.deadlineOverridden = old?.google?.deadlineOverridden ?? false
            updatedSource.completionOverride = old?.google?.completionOverride
            task.google = updatedSource
            task.title = item.title
            if !updatedSource.deadlineOverridden {
                task.dueAt = item.deadline(hour: defaultHour, calendar: calendar)
            }
            switch updatedSource.completionOverride {
            case .incomplete: task.completedAt = nil
            case .completed: task.completedAt = task.completedAt ?? now
            case nil: task.completedAt = task.completedAt ?? item.completedAt
            }
            imported.append(task)
        }
        let keys = Set(imported.compactMap { $0.google?.key })
        let retained = tasks.filter { task in
            guard let source = task.google, source.connectionID == connectionID else { return true }
            return task.completedAt != nil && !keys.contains(source.key)
        }
        save(retained + imported)
    }

    func updateGoogleDefaultHour(_ hour: Int, calendar: Calendar = .autoupdatingCurrent) {
        var updated = tasks
        for index in updated.indices {
            guard let source = updated[index].google, !source.deadlineOverridden else { continue }
            updated[index].dueAt = GoogleTaskImport.deadline(day: source.dueDay, hour: hour, calendar: calendar)
        }
        save(updated)
    }

    func detachGoogleTasks(connectionID: UUID) {
        var updated = tasks
        for index in updated.indices where updated[index].google?.connectionID == connectionID {
            updated[index].google = nil
        }
        save(updated)
        dismissedGoogleTasks = dismissedGoogleTasks.filter { !$0.hasPrefix(connectionID.uuidString + "/") }
        defaults.set(Array(dismissedGoogleTasks), forKey: "dismissedGoogleTasks")
    }

    func complete(_ id: UUID, now: Date = .now) {
        guard let index = tasks.firstIndex(where: { $0.id == id && $0.completedAt == nil }) else { return }
        var updated = tasks
        updated[index].completedAt = now
        updated[index].google?.completionOverride = .completed
        save(updated)
    }

    func reopen(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id && $0.completedAt != nil }) else { return }
        var updated = tasks
        updated[index].completedAt = nil
        updated[index].google?.completionOverride = .incomplete
        save(updated)
    }

    func delete(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if let key = tasks[index].google?.key {
            dismissedGoogleTasks.insert(key)
            defaults.set(Array(dismissedGoogleTasks), forKey: "dismissedGoogleTasks")
        }
        var updated = tasks
        updated.remove(at: index)
        save(updated)
    }

    @discardableResult
    private func save(_ updated: [DailyTask]) -> Bool {
        guard let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        tasks = updated
        return true
    }
}
