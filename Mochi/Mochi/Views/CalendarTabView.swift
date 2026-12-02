import SwiftUI

/// Calendar tab: a month you can click through on the left, the chosen day's events on the right.
struct CalendarTabView: View {
    @ObservedObject var calendarService: CalendarService = .shared
    @ObservedObject var timer: FocusTimer = .shared
    @AppStorage(MochiPreferences.weekStartsOnMondayKey) private var weekStartsOnMonday = false
    @AppStorage(MochiPreferences.showAllDayEventsKey) private var showAllDay = true
    @State private var month = Date()
    @State private var selectedDay = Date()

    static let panelHeight: CGFloat = 214
    private let calendar = Calendar.current

    var body: some View {
        Group {
            switch calendarService.access {
            case .granted:
                HStack(alignment: .top, spacing: 16) {
                    monthGrid
                        .frame(width: 186)
                    dayEvents
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            case .notAsked:
                accessPrompt(
                    title: String(localized: "See your calendar here"),
                    detail: String(localized: "Mochi reads events from Calendar on this Mac. Nothing goes online."),
                    button: String(localized: "Allow Access"),
                    action: calendarService.requestAccess
                )
            case .denied:
                accessPrompt(
                    title: String(localized: "Calendar access is off"),
                    detail: String(localized: "Turn on Mochi in Privacy & Security › Calendars."),
                    button: String(localized: "Open Settings"),
                    action: calendarService.openPrivacySettings
                )
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            month = Date()
            selectedDay = Date()
        }
    }

    // MARK: Month grid

    private var monthGrid: some View {
        let cells = MonthGrid.cells(for: month, weekStartsOnMonday: weekStartsOnMonday, calendar: calendar)
        let eventDays = calendarService.daysWithEvents(inMonthOf: month, calendar: calendar)
        let _ = calendarService.revision
        let _ = showAllDay
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .foregroundColor(.white)
                    .panelFont(size: 13, weight: .semibold)
                Spacer()
                monthButton("chevron.left", label: "Previous month") { shiftMonth(-1) }
                Button {
                    month = Date()
                    selectedDay = Date()
                } label: {
                    Text("Today")
                        .foregroundColor(.white.opacity(0.7))
                        .panelFont(size: 10, weight: .semibold)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                monthButton("chevron.right", label: "Next month") { shiftMonth(1) }
            }

            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(Array(MonthGrid.weekdaySymbols(weekStartsOnMonday: weekStartsOnMonday, calendar: calendar).enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .foregroundColor(.white.opacity(0.4))
                        .panelFont(size: 9, weight: .semibold)
                        .frame(height: 14)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day, hasEvents: eventDays.contains(day))
                    } else {
                        Color.clear.frame(height: 22)
                    }
                }
            }
        }
    }

    private func dayCell(_ day: Int, hasEvents: Bool) -> some View {
        let date = dateFor(day: day)
        let isToday = calendar.isDateInToday(date)
        let isSelected = calendar.isDate(date, inSameDayAs: selectedDay)
        return Button { selectedDay = date } label: {
            ZStack(alignment: .bottom) {
                Circle()
                    .fill(isSelected ? MochiAccent.peach : (isToday ? Color.white.opacity(0.16) : .clear))
                    .frame(width: 21, height: 21)
                Text("\(day)")
                    .foregroundColor(isSelected ? .black : .white.opacity(0.85))
                    .panelFont(size: 10, weight: isToday || isSelected ? .bold : .medium)
                    .frame(width: 21, height: 21)
                if hasEvents && !isSelected {
                    Circle()
                        .fill(MochiAccent.lavender)
                        .frame(width: 3, height: 3)
                        .offset(y: 1)
                }
            }
            .frame(height: 22)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func monthButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(.white.opacity(0.7))
                .panelIcon(size: 10, weight: .semibold)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Day events

    private var dayEvents: some View {
        let events = calendarService.events(on: selectedDay, calendar: calendar)
        let _ = calendarService.revision
        let _ = showAllDay
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(dayTitle)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .panelFont(size: 13, weight: .semibold)
                Spacer()
                TimerPresetMenu(timer: timer) {
                    Text(timer.isActive ? FocusTimer.format(timer.remaining()) : String(localized: "+ Timer"))
                        .foregroundColor(MochiAccent.lavender)
                        .monospacedDigit()
                        .panelFont(size: 11, weight: .semibold)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .overlay(Capsule().strokeBorder(MochiAccent.lavender.opacity(0.45), lineWidth: 1))
                        .contentShape(Capsule())
                }
            }

            if events.isEmpty {
                Text("Nothing scheduled")
                    .foregroundColor(.white.opacity(0.45))
                    .panelFont(size: 12)
                    .padding(.top, 8)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(events) { event in
                            eventRow(event)
                        }
                    }
                }
            }
        }
    }

    private var dayTitle: String {
        if calendar.isDateInToday(selectedDay) { return String(localized: "Today") }
        if calendar.isDateInTomorrow(selectedDay) { return String(localized: "Tomorrow") }
        return selectedDay.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    private func eventRow(_ event: CalendarService.Event) -> some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(nsColor: event.color))
                .frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .foregroundColor(.white.opacity(0.95))
                    .lineLimit(1)
                    .panelFont(size: 12, weight: .medium)
                Text(timeText(event) + (event.location.map { " · " + $0 } ?? ""))
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(1)
                    .panelFont(size: 10)
            }
            Spacer(minLength: 4)
            if let url = event.joinURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text("Join")
                        .foregroundColor(.black)
                        .panelFont(size: 11, weight: .semibold)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.9)))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 36)
    }

    private func timeText(_ event: CalendarService.Event) -> String {
        if event.isAllDay { return String(localized: "All day") }
        return event.start.formatted(date: .omitted, time: .shortened) + " – " + event.end.formatted(date: .omitted, time: .shortened)
    }

    private func accessPrompt(title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "calendar")
                .foregroundColor(MochiAccent.lavender)
                .panelIcon(size: 18, weight: .semibold)
            Text(title)
                .foregroundColor(.white)
                .panelFont(size: 14, weight: .semibold)
            Text(detail)
                .foregroundColor(.white.opacity(0.55))
                .panelFont(size: 11)
            Button(action: action) {
                Text(button)
                    .foregroundColor(.black)
                    .panelFont(size: 12, weight: .semibold)
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(Capsule().fill(MochiAccent.lavender))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: month) {
            month = next
        }
    }

    private func dateFor(day: Int) -> Date {
        var components = calendar.dateComponents([.year, .month], from: month)
        components.day = day
        return calendar.date(from: components) ?? month
    }
}

/// The timer choices: start one (5–60 min), control a running one, or open the Clock app.
/// Used by the right-click menu on the closed notch and the "+ Timer" button in Calendar.
struct TimerMenuItems: View {
    @ObservedObject var timer: FocusTimer

    var body: some View {
        if timer.isActive {
            if timer.isPaused {
                Button("Resume Timer") { timer.resume() }
            } else {
                Button("Pause Timer") { timer.pause() }
            }
            Button("Stop Timer") { timer.cancel() }
            Divider()
        }
        Section("Start a timer") {
            ForEach(FocusTimer.presetMinutes, id: \.self) { minutes in
                Button("\(minutes) minutes") { timer.start(minutes: minutes) }
            }
        }
        Divider()
        Button("Open Clock") { FocusTimer.openClockApp() }
    }
}

struct TimerPresetMenu<Label: View>: View {
    @ObservedObject var timer: FocusTimer
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            TimerMenuItems(timer: timer)
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Timer")
    }
}
