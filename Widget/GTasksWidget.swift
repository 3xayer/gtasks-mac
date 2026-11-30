import AppIntents
import SwiftUI
import WidgetKit

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TasksEntry {
        TasksEntry(date: .now, title: "Meine Aufgaben", listId: nil, tasks: [
            WidgetTask(id: "1", title: "Einkaufen", dueLabel: "Heute", overdue: false, isSubtask: false),
            WidgetTask(id: "2", title: "Steuererklärung", dueLabel: "Gestern", overdue: true, isSubtask: false),
            WidgetTask(id: "3", title: "Mama anrufen", dueLabel: nil, overdue: false, isSubtask: false),
        ], openCount: 3, signedOut: false)
    }

    func snapshot(for configuration: SelectListIntent, in context: Context) async -> TasksEntry {
        Self.entry(for: configuration, store: .shared)
    }

    func timeline(for configuration: SelectListIntent, in context: Context) async -> Timeline<TasksEntry> {
        // Um Mitternacht neu laden (Heute/Morgen-Beschriftungen), ansonsten lädt die App das Widget nach Änderungen neu.
        let midnight = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        let refresh = min(midnight.addingTimeInterval(5), Date().addingTimeInterval(30 * 60))
        return Timeline(entries: [Self.entry(for: configuration, store: .shared)], policy: .after(refresh))
    }

    static func entry(for config: SelectListIntent, store: TaskStore) -> TasksEntry {
        let lists = store.lists()
        guard !lists.isEmpty else {
            return TasksEntry(date: .now, title: "GTasks", listId: nil, tasks: [], openCount: 0, signedOut: true)
        }

        if config.mode == .today {
            let today = DayDate.today
            let tasks = store.allTasks()
                .filter { !$0.isCompleted && ($0.dueDate.map { $0 <= today } ?? false) }
                .sorted(by: TaskOrdering.dueFirst)
            return TasksEntry(date: .now, title: "Heute", listId: nil, tasks: tasks.map { widgetTask($0, flat: true) },
                              openCount: tasks.count, signedOut: false)
        }

        let list = config.list.flatMap { sel in lists.first { $0.id == sel.id } } ?? lists[0]
        let mode: SortMode
        switch config.sort {
        case .app: mode = store.sortMode(listId: list.id)
        case .myOrder: mode = .myOrder
        case .date: mode = .date
        }
        var rows = TaskOrdering.openRows(store.tasks(listId: list.id), mode: mode)
        if !config.showSubtasks { rows = rows.filter { $0.depth == 0 } }
        let openCount = store.tasks(listId: list.id).filter { !$0.isCompleted }.count
        return TasksEntry(date: .now, title: list.title, listId: list.id,
                          tasks: rows.map { widgetTask($0.task, flat: false) },
                          openCount: openCount, signedOut: false)
    }

    private static func widgetTask(_ t: TaskItem, flat: Bool) -> WidgetTask {
        let label = t.dueDate.map { $0.relativeLabel + (t.dueMinutes.map { ", \($0.timeOfDayString)" } ?? "") }
        return WidgetTask(id: t.id, title: t.title.isEmpty ? "(Ohne Titel)" : t.title, dueLabel: label,
                          overdue: t.isOverdue, isSubtask: !flat && t.parentId != nil)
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
