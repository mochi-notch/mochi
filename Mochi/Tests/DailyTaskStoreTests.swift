import Foundation
import XCTest
@testable import Mochi

@MainActor
final class DailyTaskStoreTests: XCTestCase {
    func testLateTaskProgressesThroughAllThreeColorsAndBecomesOverdueAtMidnight() throws {
        try withStore { store, _ in
            let created = date("2026-12-09T04:57:00Z")
            XCTAssertTrue(store.add("Send notes", now: created, calendar: calendar))
            let task = try XCTUnwrap(store.activeTasks.first)

            XCTAssertEqual(task.dueAt, date("2026-12-09T05:00:00Z"))
            XCTAssertEqual(task.urgency(at: created), .fresh)
            XCTAssertEqual(task.urgency(at: created.addingTimeInterval(59)), .fresh)
            XCTAssertEqual(task.urgency(at: created.addingTimeInterval(60)), .approaching)
            XCTAssertEqual(task.urgency(at: created.addingTimeInterval(120)), .urgent)
            XCTAssertEqual(task.urgency(at: task.dueAt), .overdue)
        }
    }

    func testRolloverRespectsLocalMidnightOnDaylightSavingTransition() throws {
        try withStore { store, _ in
            let created = date("2026-03-08T05:00:00Z")
            XCTAssertTrue(store.add("Clean up", now: created, calendar: calendar))
            let task = try XCTUnwrap(store.activeTasks.first)

            XCTAssertEqual(task.dueAt, date("2026-03-09T04:00:00Z"))
            XCTAssertEqual(task.dueAt.timeIntervalSince(created), 23 * 60 * 60)
        }
    }

    func testCompletionDeletionAndOverdueOrderSurviveReload() throws {
        try withStore { store, defaults in
            let yesterday = date("2026-12-08T23:00:00Z")
            let today = date("2026-12-09T15:00:00Z")
            XCTAssertFalse(store.add(" \n ", now: yesterday, calendar: calendar))
            store.add("  Still open  ", now: yesterday, calendar: calendar)
            store.add("First finished", now: yesterday, calendar: calendar)
            store.add("Deleted", now: yesterday, calendar: calendar)
            store.add("New today", now: today, calendar: calendar)
            store.add("Last finished", now: today, calendar: calendar)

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

    func testHistoryGroupsByLocalCompletionDayWithNewestFirst() throws {
        try withStore { store, defaults in
            let created = date("2026-12-07T18:00:00Z")
            store.add("Before midnight", now: created, calendar: calendar)
            store.add("At midnight", now: created, calendar: calendar)
            store.add("Later that morning", now: created, calendar: calendar)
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
