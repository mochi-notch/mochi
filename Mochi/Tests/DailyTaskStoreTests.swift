import Foundation
import XCTest
@testable import Mochi

@MainActor
final class DailyTaskStoreTests: XCTestCase {
    func testNewTaskDeadlineDefaultsToLocalEndOfDayAcrossDST() {
        XCTAssertEqual(DailyTask.defaultDeadline(now: date("2026-03-08T15:00:00Z"), calendar: calendar), date("2026-03-09T03:59:00Z"))
        XCTAssertEqual(DailyTask.defaultDeadline(now: date("2026-11-01T15:00:00Z"), calendar: calendar), date("2026-11-02T04:59:00Z"))
    }
    func testUrgencyTracksChosenDeadlineInsteadOfAgeOrMidnight() throws {
        try withStore { store, _ in
            let created = date("2026-12-09T04:57:00Z")
            let deadline = created.addingTimeInterval(4 * 3600)
            XCTAssertTrue(store.add("Send notes", dueAt: deadline, now: created))
            let task = try XCTUnwrap(store.activeTasks.first)

            XCTAssertEqual(task.dueAt, deadline)
            XCTAssertEqual(task.urgency(at: created), .fresh)
            XCTAssertEqual(task.urgency(at: deadline.addingTimeInterval(-10801)), .fresh)
            XCTAssertEqual(task.urgency(at: deadline.addingTimeInterval(-10800)), .approaching)
            XCTAssertEqual(task.urgency(at: deadline.addingTimeInterval(-3600)), .urgent)
            XCTAssertEqual(task.urgency(at: deadline), .overdue)
        }
    }

    func testTasksCanHaveNoDeadlineAndDeadlinesCanBeEdited() throws {
        try withStore { store, _ in
            let created = date("2026-03-08T05:00:00Z")
            XCTAssertTrue(store.add("Clean up", now: created))
            let task = try XCTUnwrap(store.activeTasks.first)

            XCTAssertNil(task.dueAt)
            XCTAssertEqual(task.urgency(at: created), .unscheduled)
            let deadline = date("2026-03-09T14:30:00Z")
            store.setDeadline(task.id, to: deadline)
            XCTAssertEqual(store.activeTasks.first?.dueAt, deadline)
            store.setDeadline(task.id, to: nil)
            XCTAssertNil(store.activeTasks.first?.dueAt)
        }
    }

    func testCompletionDeletionAndOverdueOrderSurviveReload() throws {
        try withStore { store, defaults in
            let yesterday = date("2026-12-08T23:00:00Z")
            let today = date("2026-12-09T15:00:00Z")
            XCTAssertFalse(store.add(" \n ", now: yesterday))
            store.add("  Still open  ", dueAt: yesterday.addingTimeInterval(3600), now: yesterday)
            store.add("First finished", dueAt: yesterday.addingTimeInterval(3600), now: yesterday)
            store.add("Deleted", dueAt: yesterday.addingTimeInterval(3600), now: yesterday)
            store.add("New today", dueAt: today.addingTimeInterval(14400), now: today)
            store.add("Last finished", dueAt: today.addingTimeInterval(14400), now: today)

            let active = store.activeTasks
            XCTAssertEqual(active.map(\.title), ["Still open", "First finished", "Deleted", "New today", "Last finished"])
            let firstFinished = try XCTUnwrap(active.first { $0.title == "First finished" })
            let deleted = try XCTUnwrap(active.first { $0.title == "Deleted" })
            let lastFinished = try XCTUnwrap(active.first { $0.title == "Last finished" })
            store.complete(firstFinished.id, now: yesterday)
            store.delete(deleted.id)
            store.complete(deleted.id, now: today)
            store.complete(lastFinished.id, now: today)
            store.complete(firstFinished.id, now: today)

            let reloaded = DailyTaskStore(defaults: defaults)
            XCTAssertEqual(reloaded.activeTasks.map(\.title), ["Still open", "New today"])
            XCTAssertEqual(reloaded.activeTasks.first?.urgency(at: today), .overdue)
            XCTAssertEqual(reloaded.activeTasks.last?.urgency(at: today), .fresh)
            XCTAssertEqual(reloaded.priorTasks.map(\.title), ["Last finished", "First finished"])
            XCTAssertEqual(reloaded.priorTasks.last?.completedAt, yesterday)
        }
    }

    func testDeletingCompletedTaskRemovesOnlyThatTaskAfterReload() throws {
        try withStore { store, defaults in
            store.add("Remove from history")
            store.add("Keep in history")
            store.add("Keep active")
            let removed = try XCTUnwrap(store.activeTasks.first { $0.title == "Remove from history" })
            let kept = try XCTUnwrap(store.activeTasks.first { $0.title == "Keep in history" })
            store.complete(removed.id)
            store.complete(kept.id)
            XCTAssertEqual(store.priorTasks.count, 2)

            store.delete(removed.id)

            let reloaded = DailyTaskStore(defaults: defaults)
            XCTAssertEqual(reloaded.priorTasks.map(\.id), [kept.id])
            XCTAssertEqual(reloaded.activeTasks.map(\.title), ["Keep active"])
        }
    }

    func testReopeningTaskPreservesDeadlineAndRemovesItFromHistoryAfterReload() throws {
        try withStore { store, defaults in
            let deadline = date("2026-12-10T15:30:00Z")
            store.add("Reopen me", dueAt: deadline)
            store.add("Keep completed")
            let reopened = try XCTUnwrap(store.activeTasks.first { $0.title == "Reopen me" })
            let kept = try XCTUnwrap(store.activeTasks.first { $0.title == "Keep completed" })
            store.complete(reopened.id)
            store.complete(kept.id)
            store.reopen(reopened.id)
            store.reopen(UUID())
            let reload = DailyTaskStore(defaults: defaults)
            XCTAssertEqual(reload.activeTasks.map(\.id), [reopened.id])
            XCTAssertEqual(reload.activeTasks.first?.dueAt, deadline)
            XCTAssertEqual(reload.priorTasks.map(\.id), [kept.id])
        }
    }

    func testReopeningGoogleTaskSurvivesRefreshOfRemoteCompletion() throws {
        try withStore { store, defaults in
            let connectionID = UUID()
            let remote = GoogleTaskImport(listID: "list", listTitle: "My tasks", taskID: "done",
                title: "Completed in Google", dueDay: nil, completedAt: .now)
            store.mergeGoogle([remote], connectionID: connectionID, defaultHour: 18)
            let completed = try XCTUnwrap(store.priorTasks.first)
            store.reopen(completed.id)
            let reload = DailyTaskStore(defaults: defaults)
            reload.mergeGoogle([remote], connectionID: connectionID, defaultHour: 18)
            XCTAssertEqual(reload.activeTasks.map(\.id), [completed.id])
            XCTAssertTrue(reload.priorTasks.isEmpty)
            reload.complete(completed.id)
            reload.mergeGoogle([remote], connectionID: connectionID, defaultHour: 18)
            XCTAssertTrue(reload.activeTasks.isEmpty)
            XCTAssertEqual(reload.priorTasks.map(\.id), [completed.id])
        }
    }

    func testHistoryGroupsByLocalCompletionDayWithNewestFirst() throws {
        try withStore { store, defaults in
            let created = date("2026-12-07T18:00:00Z")
            store.add("Before midnight", now: created)
            store.add("At midnight", now: created)
            store.add("Later that morning", now: created)
            let tasks = store.activeTasks
            let before = try XCTUnwrap(tasks.first { $0.title == "Before midnight" })
            let midnight = try XCTUnwrap(tasks.first { $0.title == "At midnight" })
            let morning = try XCTUnwrap(tasks.first { $0.title == "Later that morning" })
            store.complete(before.id, now: date("2026-12-09T04:59:00Z"))
            store.complete(midnight.id, now: date("2026-12-09T05:00:00Z"))
            store.complete(morning.id, now: date("2026-12-09T13:00:00Z"))

            let reloaded = DailyTaskStore(defaults: defaults)
            let days = reloaded.priorTaskDays(calendar: calendar)
            XCTAssertEqual(days.map(\.date), [date("2026-12-09T05:00:00Z"), date("2026-12-08T05:00:00Z")])
            XCTAssertEqual(days.map { $0.tasks.map(\.title) }, [
                ["Later that morning", "At midnight"],
                ["Before midnight"]
            ])

            reloaded.delete(before.id)
            XCTAssertEqual(reloaded.priorTaskDays(calendar: calendar).map(\.date), [date("2026-12-09T05:00:00Z")])
        }
    }

    func testLegacyMidnightTasksArePreservedAndRemainEditable() throws {
        try withStore { _, defaults in
            struct LegacyTask: Codable {
                let id: UUID
                let title: String
                let createdAt: Date
                let dueAt: Date
            }
            let legacy = LegacyTask(id: UUID(), title: "Existing task", createdAt: .distantPast,
                dueAt: date("2026-12-09T05:00:00Z"))
            defaults.set(try JSONEncoder().encode([legacy]), forKey: "dailyTasks")
            let reloaded = DailyTaskStore(defaults: defaults)
            XCTAssertEqual(reloaded.activeTasks.first?.id, legacy.id)
            XCTAssertEqual(reloaded.activeTasks.first?.dueAt, legacy.dueAt)
            reloaded.setDeadline(legacy.id, to: date("2026-12-09T15:30:00Z"))
            XCTAssertEqual(DailyTaskStore(defaults: defaults).activeTasks.first?.dueAt, date("2026-12-09T15:30:00Z"))
        }
    }

    func testTasksThatCannotBeReadAreKeptBeforeTheFirstSave() throws {
        try withStore { _, defaults in
            let unreadable = Data("[{\"title\":\"from a newer Mochi\"}]".utf8)
            defaults.set(unreadable, forKey: "dailyTasksV2")

            let store = DailyTaskStore(defaults: defaults)
            XCTAssertTrue(store.activeTasks.isEmpty)
            XCTAssertTrue(store.add("New"))

            XCTAssertEqual(defaults.data(forKey: "dailyTasksV2.unreadable"), unreadable)
            XCTAssertEqual(DailyTaskStore(defaults: defaults).activeTasks.map(\.title), ["New"])
        }
    }

    func testAnEarlierUnreadableCopyIsNotOverwritten() throws {
        try withStore { _, defaults in
            let first = Data("first".utf8)
            defaults.set(first, forKey: "dailyTasksV2.unreadable")
            defaults.set(Data("second".utf8), forKey: "dailyTasksV2")

            XCTAssertTrue(DailyTaskStore(defaults: defaults).add("New"))

            XCTAssertEqual(defaults.data(forKey: "dailyTasksV2.unreadable"), first)
        }
    }

    func testReadableTasksLeaveNoUnreadableCopy() throws {
        try withStore { store, defaults in
            store.add("Fine")
            XCTAssertTrue(DailyTaskStore(defaults: defaults).add("Another"))
            XCTAssertNil(defaults.data(forKey: "dailyTasksV2.unreadable"))
        }
    }

    func testGoogleDatesStayOnTheirCalendarDayAcrossTimeZonesAndDST() throws {
        XCTAssertEqual(GoogleTaskImport.deadline(day: "2026-03-08", hour: 18, calendar: calendar), date("2026-03-08T22:00:00Z"))
        XCTAssertEqual(GoogleTaskImport.deadline(day: "2026-11-01", hour: 18, calendar: calendar), date("2026-11-01T23:00:00Z"))
        XCTAssertNil(GoogleTaskImport.deadline(day: nil, hour: 18, calendar: calendar))
        XCTAssertNil(GoogleTaskImport.deadline(day: "2026-02-30", hour: 18, calendar: calendar))
    }

    func testGoogleRefreshPreservesLocalEditsCompletionsAndDismissals() throws {
        try withStore { store, defaults in
            let connectionID = UUID()
            let snapshot = (1...3).map { GoogleTaskImport(listID: "list", listTitle: "My tasks", taskID: "\($0)",
                title: "Task \($0)", dueDay: "2026-12-09", completedAt: nil) }
            store.mergeGoogle(snapshot, connectionID: connectionID, defaultHour: 18, calendar: calendar)
            let first = try XCTUnwrap(store.activeTasks.first { $0.title == "Task 1" })
            let second = try XCTUnwrap(store.activeTasks.first { $0.title == "Task 2" })
            let third = try XCTUnwrap(store.activeTasks.first { $0.title == "Task 3" })
            let chosen = date("2026-12-09T16:45:00Z")
            store.setDeadline(first.id, to: chosen)
            store.complete(second.id)
            store.delete(third.id)
            let reloaded = DailyTaskStore(defaults: defaults)
            reloaded.mergeGoogle(snapshot, connectionID: connectionID, defaultHour: 20, calendar: calendar)
            XCTAssertEqual(reloaded.activeTasks.map(\.id), [first.id])
            XCTAssertEqual(reloaded.activeTasks.first?.dueAt, chosen)
            XCTAssertEqual(reloaded.priorTasks.map(\.id), [second.id])
            reloaded.detachGoogleTasks(connectionID: connectionID)
            XCTAssertNil(reloaded.activeTasks.first?.google)
            XCTAssertEqual(reloaded.activeTasks.first?.dueAt, chosen)
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func withStore(_ body: (DailyTaskStore, UserDefaults) throws -> Void) throws {
        let name = "DailyTaskStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(DailyTaskStore(defaults: defaults), defaults)
    }
}
