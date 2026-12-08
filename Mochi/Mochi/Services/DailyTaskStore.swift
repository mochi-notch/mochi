import Combine
import Foundation

struct DailyTask: Identifiable, Codable, Equatable {
    enum Urgency {
        case fresh, approaching, urgent, overdue
    }

    let id: UUID
    let title: String
    let createdAt: Date
    let dueAt: Date
    var completedAt: Date?

    func urgency(at date: Date) -> Urgency {
        guard date < dueAt else { return .overdue }
        let available = dueAt.timeIntervalSince(createdAt)
        let remaining = dueAt.timeIntervalSince(date)
        if remaining > available * 2 / 3 { return .fresh }
        if remaining > available / 3 { return .approaching }
        return .urgent
    }
}

@MainActor
final class DailyTaskStore: ObservableObject {
    struct CompletedDay: Identifiable {
        let date: Date
        var tasks: [DailyTask]

        var id: Date { date }
    }

    static let shared = DailyTaskStore()
    private static let storageKey = "dailyTasks"

    private let defaults: UserDefaults
    @Published private var tasks: [DailyTask]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tasks = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([DailyTask].self, from: $0) } ?? []
    }

    // Sorting by midnight puts overdue tasks first, with the oldest day at the top.
    var activeTasks: [DailyTask] {
        tasks.filter { $0.completedAt == nil }.sorted { first, second in
            if first.dueAt != second.dueAt { return first.dueAt < second.dueAt }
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
    func add(_ title: String, now: Date = .now, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let day = calendar.dateInterval(of: .day, for: now) else { return false }
        return save(tasks + [DailyTask(id: UUID(), title: title, createdAt: now, dueAt: day.end)])
    }

    func complete(_ id: UUID, now: Date = .now) {
        guard let index = tasks.firstIndex(where: { $0.id == id && $0.completedAt == nil }) else { return }
        var updated = tasks
        updated[index].completedAt = now
        save(updated)
    }

    func delete(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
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
