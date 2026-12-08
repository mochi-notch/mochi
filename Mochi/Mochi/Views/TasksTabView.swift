import SwiftUI

struct TasksTabView: View {
    static let panelHeight: CGFloat = 238

    @Binding var draft: String?
    @ObservedObject var store: DailyTaskStore = .shared
    @FocusState private var composerFocused: Bool
    @State private var showingPriorTasks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Group {
                    if showingPriorTasks {
                        Text("Prior Tasks")
                    } else {
                        Text("Tasks")
                    }
                }
                .panelFont(.title, weight: .semibold)
                .foregroundStyle(MochiInk.primary)
                .accessibilityAddTraits(.isHeader)

                Spacer()

                if showingPriorTasks {
                    headerButton("Back", symbol: "chevron.left") { showingPriorTasks = false }
                } else {
                    headerButton("Prior Tasks", symbol: "clock.arrow.circlepath") { showingPriorTasks = true }
                    if draft == nil {
                        headerButton("New Task", symbol: "plus") { draft = "" }
                    }
                }
            }

            if showingPriorTasks {
                priorTaskHistory
            } else {
                if draft != nil { composer }

                let activeTasks = store.activeTasks
                if activeTasks.isEmpty {
                    emptyState("No tasks yet")
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        taskList(activeTasks) { task in
                            activeRow(task, urgency: task.urgency(at: context.date))
                        }
                    }
                }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var composer: some View {
        HStack(spacing: 6) {
            TextField("Task name", text: Binding(
                get: { draft ?? "" },
                set: { draft = $0 }
            ))
            .textFieldStyle(.plain)
            .panelFont(.body)
            .foregroundStyle(MochiInk.primary)
            .focused($composerFocused)
            .onSubmit(saveTask)
            .task { composerFocused = true }

            headerButton("Add", symbol: "return", action: saveTask)
                .disabled(draft?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            iconButton("Discard draft", symbol: "xmark", color: MochiInk.secondary) {
                closeComposer()
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(MochiFill.secondary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func saveTask() {
        guard let draft, store.add(draft) else { return }
        closeComposer()
    }

    private func closeComposer() {
        composerFocused = false
        draft = nil
    }

    private func taskList<Row: View>(
        _ tasks: [DailyTask],
        @ViewBuilder row: @escaping (DailyTask) -> Row
    ) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(tasks, content: row)
            }
        }
    }

    private func emptyState(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .panelFont(.body)
            .foregroundStyle(MochiInk.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var priorTaskHistory: some View {
        let days = store.priorTaskDays()
        if days.isEmpty {
            emptyState("No completed tasks yet")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.tasks, content: priorRow)
                        } header: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(day.date, format: .dateTime.month(.wide).day().year())
                                    .panelFont(.footnote, weight: .semibold)
                                    .foregroundStyle(MochiInk.primary)
                                    .accessibilityAddTraits(.isHeader)
                                Divider().background(MochiFill.separator)
                            }
                            .padding(.top, 6)
                        }
                    }
                }
            }
        }
    }

    private func activeRow(_ task: DailyTask, urgency: DailyTask.Urgency) -> some View {
        HStack(spacing: 6) {
            iconButton("Complete task", symbol: "circle", color: urgency.accent) {
                store.complete(task.id)
            }

            Text(task.title)
                .panelFont(.body, weight: .medium)
                .foregroundStyle(MochiInk.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityValue(Text(urgency.label))

            if urgency == .overdue {
                Text("Overdue")
                    .panelFont(.caption, weight: .semibold)
                    .foregroundStyle(Color(red: 1, green: 0.63, blue: 0.65))
                    .accessibilityHidden(true)
            }

            deleteButton(for: task)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(urgency.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func priorRow(_ task: DailyTask) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .panelIcon(size: 15)
                .foregroundStyle(TerminalColors.green)
                .frame(width: 26)
                .accessibilityHidden(true)

            Text(task.title)
                .panelFont(.body, weight: .medium)
                .foregroundStyle(MochiInk.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            deleteButton(for: task)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(MochiFill.tertiary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func deleteButton(for task: DailyTask) -> some View {
        iconButton("Delete task", symbol: "trash", color: MochiInk.secondary) {
            store.delete(task.id)
        }
    }

    private func headerButton(
        _ label: LocalizedStringKey,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .panelFont(.footnote, weight: .semibold)
                .foregroundStyle(MochiInk.primary)
                .padding(.horizontal, 8)
                .frame(height: 25)
                .background(MochiFill.primary, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    private func iconButton(
        _ label: LocalizedStringKey,
        symbol: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .panelIcon(size: 13, weight: .medium)
                .foregroundStyle(color)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

private extension DailyTask.Urgency {
    var accent: Color {
        switch self {
        case .fresh: TerminalColors.green
        case .approaching: Color(red: 1, green: 0.82, blue: 0.32)
        case .urgent: TerminalColors.red
        case .overdue: Color(red: 0.92, green: 0.40, blue: 0.45)
        }
    }

    var background: Color {
        switch self {
        case .overdue: Color(red: 0.32, green: 0.06, blue: 0.09)
        default: accent.opacity(0.15)
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .fresh: "Due today"
        case .approaching: "Due later today"
        case .urgent: "Due soon"
        case .overdue: "Overdue"
        }
    }
}
