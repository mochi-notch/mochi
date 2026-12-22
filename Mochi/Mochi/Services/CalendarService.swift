import AppKit
import Combine
import EventKit
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "CalendarService")

/// Reads events from the Mac's own calendar store (iCloud, Google and anything else set up in
/// Calendar.app). macOS asks once for access; nothing is fetched from the internet.
@MainActor
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    enum Access: Equatable {
        case notAsked, granted, denied
    }

    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let location: String?
        let color: NSColor
        let joinURL: URL?
    }

    struct CalendarInfo: Identifiable, Equatable {
        let id: String
        let title: String
        let color: NSColor
        let source: String
    }

    @Published private(set) var access: Access = .notAsked
    /// Bumped whenever the calendar database changes, so views refetch.
    @Published private(set) var revision = 0

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?

    init() {
        access = Self.currentAccess()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    nonisolated static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    func requestAccess() {
        Task {
            do {
                let granted = try await store.requestFullAccessToEvents()
                access = granted ? .granted : .denied
                revision += 1
            } catch {
                logger.error("Calendar access failed: \(error.localizedDescription, privacy: .public)")
                access = Self.currentAccess()
            }
        }
    }

    /// Settings changed which calendars or events show; redraw.
    func settingsChanged() {
        revision += 1
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Reading

    var calendars: [CalendarInfo] {
        guard access == .granted else { return [] }
        return store.calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, color: $0.color, source: $0.source?.title ?? "") }
            .sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    private var visibleCalendars: [EKCalendar]? {
        let hidden = MochiPreferences.hiddenCalendarIDs()
        let calendars = store.calendars(for: .event).filter { !hidden.contains($0.calendarIdentifier) }
        return calendars.isEmpty ? nil : calendars
    }

    func events(on day: Date, calendar: Calendar = .current) -> [Event] {
        guard access == .granted, let calendars = visibleCalendars else { return [] }
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let showAllDay = MochiPreferences.bool(MochiPreferences.showAllDayEventsKey)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return store.events(matching: predicate)
            .filter { showAllDay || !$0.isAllDay }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map { event in
                Event(
                    id: event.eventIdentifier ?? UUID().uuidString,
                    title: event.title ?? String(localized: "Untitled"),
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    location: event.location?.isEmpty == false ? event.location : nil,
                    color: event.calendar?.color ?? .systemBlue,
                    joinURL: Self.meetingURL(url: event.url, location: event.location, notes: event.notes)
                )
            }
    }

    /// Days in the month around `month` that have at least one event, as day numbers.
    func daysWithEvents(inMonthOf month: Date, calendar: Calendar = .current) -> Set<Int> {
        guard access == .granted, let calendars = visibleCalendars,
              let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let showAllDay = MochiPreferences.bool(MochiPreferences.showAllDayEventsKey)
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
        var days = Set<Int>()
        for event in store.events(matching: predicate) where showAllDay || !event.isAllDay {
            var day = max(event.startDate, interval.start)
            let last = min(event.endDate.addingTimeInterval(-1), interval.end.addingTimeInterval(-1))
            while day <= last {
                days.insert(calendar.component(.day, from: day))
                guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) else { break }
                day = next
            }
        }
        return days
    }

    /// A Zoom, Meet, Teams or Webex link from the event, if it has one. Always https: an invitation can hold any link.
    nonisolated static func meetingURL(url: URL?, location: String?, notes: String?) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]
        func meeting(_ url: URL) -> URL? {
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host?.lowercased(),
                  hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
            guard scheme == "http" else { return url }
            // A bare "zoom.us/j/1" in an invitation is read as http.
            var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            components?.scheme = "https"
            return components?.url
        }
        if let url, let link = meeting(url) { return link }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in [location, notes].compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                if let found = match.url, let link = meeting(found) { return link }
            }
        }
        return nil
    }
}

/// The month grid's days, Sunday- or Monday-first, padded with blanks before the 1st.
nonisolated enum MonthGrid {
    static func selectedDay(afterShiftingMonthBy delta: Int, from day: Date, today: Date, calendar: Calendar) -> Date? {
        guard let start = calendar.dateInterval(of: .month, for: day)?.start,
              let shiftedDate = calendar.date(byAdding: .month, value: delta, to: start),
              let destination = calendar.dateInterval(of: .month, for: shiftedDate) else { return nil }
        return calendar.isDate(today, equalTo: destination.start, toGranularity: .month)
            ? calendar.startOfDay(for: today)
            : destination.start
    }

    static func cells(for month: Date, weekStartsOnMonday: Bool, calendar: Calendar = .current) -> [Int?] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let dayCount = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: interval.start) // 1 = Sunday
        let leading = weekStartsOnMonday ? (weekday + 5) % 7 : weekday - 1
        return Array(repeating: nil, count: leading) + (1...dayCount).map { Optional($0) }
    }

    static func weekdaySymbols(weekStartsOnMonday: Bool, calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return weekStartsOnMonday ? Array(symbols[1...] + symbols[..<1]) : symbols
    }
}
