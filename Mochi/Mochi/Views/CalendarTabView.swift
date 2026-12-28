import SwiftUI

/// Calendar tab: a month you can click through on the left, the chosen day's events on the right.
struct CalendarTabView: View {
    @ObservedObject var calendarService: CalendarService = .shared
    @ObservedObject var timer: FocusTimer = .shared
    @Environment(\.panelScale) private var panelScale
    @AppStorage(MochiPreferences.weekStartsOnMondayKey) private var weekStartsOnMonday = false
    @AppStorage(MochiPreferences.showAllDayEventsKey) private var showAllDay = true
    @State private var selectedDay = Date()

    static let panelHeight: CGFloat = 232
    private let calendar = Calendar.current

    var body: some View {
        Group {
            switch calendarService.access {
            case .granted:
                HStack(alignment: .top, spacing: 16 * panelScale) {
                    monthGrid
                        .frame(width: 186 * panelScale)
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
        .padding(.horizontal, 14 * panelScale)
        .padding(.top, 6 * panelScale)
        .padding(.bottom, 10 * panelScale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            selectedDay = calendar.startOfDay(for: Date())
        }
    }

    // MARK: Month grid

    private var monthGrid: some View {
        let month = calendar.dateInterval(of: .month, for: selectedDay)?.start ?? selectedDay
        let cells = MonthGrid.cells(for: month, weekStartsOnMonday: weekStartsOnMonday, calendar: calendar)
        let eventDays = calendarService.daysWithEvents(inMonthOf: month, calendar: calendar)
        let isTodaySelected = calendar.isDateInToday(selectedDay)
        let _ = calendarService.revision
        let _ = showAllDay
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return VStack(alignment: .leading, spacing: 6 * panelScale) {
            HStack(spacing: 4 * panelScale) {
                monthButton("chevron.backward", label: "Previous month") { shiftMonth(-1) }
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .foregroundColor(.white)
                    .panelFont(.headline, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                monthButton("chevron.forward", label: "Next month") { shiftMonth(1) }
            }

            LazyVGrid(columns: columns, spacing: 2 * panelScale) {
                ForEach(Array(MonthGrid.weekdaySymbols(weekStartsOnMonday: weekStartsOnMonday, calendar: calendar).enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .foregroundColor(MochiInk.tertiary)
                        .panelFont(.caption, weight: .semibold)
                        .frame(height: 14 * panelScale)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day, let date = calendar.date(byAdding: .day, value: day - 1, to: month) {
                        dayCell(day, date: date, hasEvents: eventDays.contains(day))
                    } else {
                        Color.clear.frame(height: 22 * panelScale)
                    }
                }
            }

            Spacer(minLength: 0)

            Button {
                selectDay(Date())
            } label: {
                Text("Today")
                    .foregroundColor(isTodaySelected ? MochiInk.tertiary : MochiAccent.lavender)
                    .panelFont(.caption, weight: .semibold)
                    .padding(.horizontal, 6 * panelScale)
                    .frame(height: 20 * panelScale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isTodaySelected)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func dayCell(_ day: Int, date: Date, hasEvents: Bool) -> some View {
        let isToday = calendar.isDateInToday(date)
        let isSelected = calendar.isDate(date, inSameDayAs: selectedDay)
        return Button { selectDay(date) } label: {
            ZStack(alignment: .bottom) {
                Circle()
                    .fill(isSelected ? MochiAccent.peach : (isToday ? MochiFill.primary : .clear))
                    .frame(width: 21 * panelScale, height: 21 * panelScale)
                Text("\(day)")
                    .foregroundColor(isSelected ? .black : MochiInk.primary)
                    .panelFont(.caption, weight: isToday || isSelected ? .bold : .medium)
                    .frame(width: 21 * panelScale, height: 21 * panelScale)
                if hasEvents && !isSelected {
                    Circle()
                        .fill(MochiAccent.lavender)
                        .frame(width: 3 * panelScale, height: 3 * panelScale)
                        .offset(y: panelScale)
                }
            }
            .frame(height: 22 * panelScale)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func monthButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(MochiInk.secondary)
                .panelIcon(size: 10, weight: .semibold)
                .frame(width: 20 * panelScale, height: 20 * panelScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .help(Text(label))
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
                    .panelFont(.headline, weight: .semibold)
                Spacer()
                TimerPresetMenu(timer: timer) {
                    CalendarTimerLabel(timer: timer)
                        .foregroundColor(MochiAccent.lavender)
                        .monospacedDigit()
                        .panelFont(.footnote, weight: .semibold)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .overlay(Capsule().strokeBorder(MochiAccent.lavender.opacity(0.45), lineWidth: 1))
                        .contentShape(Capsule())
                }
            }

            if events.isEmpty {
                Text("Nothing scheduled")
                    .foregroundColor(MochiInk.tertiary)
                    .panelFont(.body)
                    .padding(.top, 8)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(events) { event in
                            eventRow(event)
                        }
                    }
                }
                .id(selectedDay)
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
                    .foregroundColor(MochiInk.primary)
                    .lineLimit(1)
                    .panelFont(.body, weight: .medium)
                Text(timeText(event) + (event.location.map { " · " + $0 } ?? ""))
                    .foregroundColor(MochiInk.secondary)
                    .lineLimit(1)
                    .panelFont(.caption)
            }
            Spacer(minLength: 4)
            if let url = event.joinURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text("Join")
                        .foregroundColor(.black)
                        .panelFont(.footnote, weight: .semibold)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Capsule().fill(MochiInk.primary))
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
                .panelFont(.title, weight: .semibold)
            Text(detail)
                .foregroundColor(MochiInk.secondary)
                .panelFont(.footnote)
            Button(action: action) {
                Text(button)
                    .foregroundColor(.black)
                    .panelFont(.body, weight: .semibold)
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(Capsule().fill(MochiAccent.lavender))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private func shiftMonth(_ delta: Int) {
        guard let day = MonthGrid.selectedDay(afterShiftingMonthBy: delta, from: selectedDay, today: Date(), calendar: calendar) else { return }
        selectDay(day)
    }

    private func selectDay(_ day: Date) {
        guard !calendar.isDate(day, inSameDayAs: selectedDay) else { return }
        selectedDay = calendar.startOfDay(for: day)
        HapticService.shared.playNavigationTap()
    }
}

struct CalendarTimerLabel: View {
    @ObservedObject var timer: FocusTimer
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    var body: some View {
        if let start = tickStart(isAnimationPaused: isAnimationPaused) {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(countdown(at: context.date))
            }
        } else if timer.isActive {
            Text(countdown(at: Date()))
        } else {
            Text("+ Timer")
        }
    }

    func tickStart(isAnimationPaused: Bool) -> Date? {
        guard !isAnimationPaused, let end = timer.endDate else { return nil }
        return end.addingTimeInterval(-timer.duration)
    }

    func countdown(at date: Date) -> String {
        FocusTimer.format(timer.remaining(at: date))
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
