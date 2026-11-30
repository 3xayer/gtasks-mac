import AppIntents
import SwiftUI
import WidgetKit

struct WidgetTask: Identifiable, Hashable {
    let id: String
    let title: String
    let dueLabel: String?
    let overdue: Bool
    let isSubtask: Bool
}

struct TasksEntry: TimelineEntry {
    let date: Date
    let title: String
    let listId: String?
    let tasks: [WidgetTask]
    let openCount: Int
    let signedOut: Bool
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TasksEntry {
        TasksEntry(date: .now, title: "Meine Aufgaben", listId: nil, tasks: [
            WidgetTask(id: "1", title: "Einkaufen", dueLabel: "Heute", overdue: false, isSubtask: false),
            WidgetTask(id: "2", title: "Steuererklärung", dueLabel: "Gestern", overdue: true, isSubtask: false),
            WidgetTask(id: "3", title: "Mama anrufen", dueLabel: nil, overdue: false, isSubtask: false),
        ], openCount: 3, signedOut: false)
    }

    func snapshot(for configuration: SelectListIntent, in context: Context) async -> TasksEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: SelectListIntent, in context: Context) async -> Timeline<TasksEntry> {
        // Um Mitternacht neu laden (Heute/Morgen-Beschriftungen), ansonsten lädt die App das Widget nach Änderungen neu.
        let midnight = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        let refresh = min(midnight.addingTimeInterval(5), Date().addingTimeInterval(30 * 60))
        return Timeline(entries: [entry(for: configuration)], policy: .after(refresh))
    }

    private func entry(for config: SelectListIntent) -> TasksEntry {
        let store = TaskStore.shared
        let lists = store.lists()
        guard !lists.isEmpty else {
            return TasksEntry(date: .now, title: "GTasks", listId: nil, tasks: [], openCount: 0, signedOut: true)
        }

        if config.mode == .today {
            let today = DayDate.today
            let tasks = store.allTasks()
                .filter { !$0.isCompleted && ($0.dueDate.map { $0 <= today } ?? false) }
                .sorted { ($0.dueDate!, $0.dueMinutes ?? -1) < ($1.dueDate!, $1.dueMinutes ?? -1) }
            return TasksEntry(date: .now, title: "Heute", listId: nil, tasks: tasks.map(Self.widgetTask),
                              openCount: tasks.count, signedOut: false)
        }

        let list = config.list.flatMap { sel in lists.first { $0.id == sel.id } } ?? lists[0]
        let all = store.tasks(listId: list.id).filter { !$0.isCompleted }
        let ids = Set(all.map(\.id))
        var ordered: [TaskItem] = []
        for parent in all.filter({ $0.parentId == nil || !ids.contains($0.parentId!) }).sorted(by: { $0.sortKey < $1.sortKey }) {
            ordered.append(parent)
            ordered += all.filter { $0.parentId == parent.id }.sorted { $0.sortKey < $1.sortKey }
        }
        return TasksEntry(date: .now, title: list.title, listId: list.id, tasks: ordered.map(Self.widgetTask),
                          openCount: all.count, signedOut: false)
    }

    private static func widgetTask(_ t: TaskItem) -> WidgetTask {
        var label: String?
        if let due = t.dueDate {
            label = Self.label(for: due) + (t.dueMinutes.map { ", \($0.timeOfDayString)" } ?? "")
        }
        return WidgetTask(id: t.id, title: t.title.isEmpty ? "(Ohne Titel)" : t.title, dueLabel: label,
                          overdue: t.isOverdue, isSubtask: t.parentId != nil)
    }

    private static func label(for day: DayDate) -> String {
        let today = DayDate.today
        if day == today { return "Heute" }
        if day == today.adding(days: 1) { return "Morgen" }
        if day == today.adding(days: -1) { return "Gestern" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "de_DE")
        fmt.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return fmt.string(from: day.date())
    }
}

struct TasksWidgetView: View {
    let entry: TasksEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if entry.signedOut {
                VStack(spacing: 6) {
                    Image(systemName: "checklist").font(.title)
                    Text("GTasks öffnen und bei Google anmelden").font(.caption).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
            } else {
                content
            }
        }
        .containerBackground(.background, for: .widget)
        .widgetURL(entry.listId.map(DeepLink.list) ?? URL(string: "gtasks://open"))
    }

    private var maxRows: Int {
        switch family {
        case .systemSmall: return 4
        case .systemMedium: return 4
        case .systemLarge: return 11
        default: return 20
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 4 : 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                Spacer()
                Text("\(entry.openCount)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if entry.tasks.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: 4) {
                        Image(systemName: "checkmark.circle").font(.title2)
                        Text("Alles erledigt").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                ForEach(entry.tasks.prefix(maxRows)) { task in
                    row(task)
                }
                if entry.tasks.count > maxRows {
                    Text("+ \(entry.tasks.count - maxRows) weitere")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ task: WidgetTask) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button(intent: ToggleTaskIntent(taskId: task.id)) {
                Image(systemName: "circle")
                    .font(family == .systemSmall ? .caption : .body)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 0) {
                Text(task.title)
                    .font(family == .systemSmall ? .caption : .callout)
                    .lineLimit(1)
                if family != .systemSmall, let due = task.dueLabel {
                    Text(due)
                        .font(.caption2)
                        .foregroundStyle(task.overdue ? .red : .secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, task.isSubtask ? 14 : 0)
    }
}

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: AppGroup.widgetKind, intent: SelectListIntent.self, provider: Provider()) { entry in
            TasksWidgetView(entry: entry)
        }
        .configurationDisplayName("Aufgaben")
        .description("Offene Google-Aufgaben einer Liste oder alles, was heute fällig ist – direkt abhaken.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct GTasksWidgetBundle: WidgetBundle {
    var body: some Widget {
        TasksWidget()
    }
}
