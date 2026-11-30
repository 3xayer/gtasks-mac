import AppKit
import SwiftUI

enum SidebarItem: Hashable {
    case planned
    case list(String)
}

enum SortMode: String, CaseIterable, Identifiable {
    case myOrder, date
    var id: String { rawValue }
    var title: String { self == .myOrder ? "Meine Reihenfolge" : "Datum" }
}

/// Zeilen für die Anzeige: Hauptaufgaben mit eingerückten Unteraufgaben.
struct TaskRowItem: Identifiable, Hashable {
    let task: TaskItem
    let depth: Int
    var id: String { task.id }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var lists: [TaskList] = []
    @Published private(set) var tasksByList: [String: [TaskItem]] = [:]
    @Published var selection: SidebarItem? {
        didSet {
            if case .list(let id) = selection { UserDefaults.standard.set(id, forKey: "lastListId") }
        }
    }
    @Published var selectedTaskId: String?
    @Published var focusNewTask = false

    let store = TaskStore.shared
    /// Von der Haupt-View gesetzt, damit z. B. Mitteilungen das Fenster öffnen können.
    var openMainWindow: (() -> Void)?

    private init() {
        NotificationCenter.default.addObserver(forName: .taskStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        reload()
        if let last = UserDefaults.standard.string(forKey: "lastListId"), lists.contains(where: { $0.id == last }) {
            selection = .list(last)
        } else if let first = lists.first {
            selection = .list(first.id)
        }
        NotificationScheduler.shared.onOpenTask = { [weak self] id in self?.reveal(taskId: id) }
    }

    func reload() {
        lists = store.lists()
        tasksByList = Dictionary(grouping: store.allTasks(), by: \.listId)
        if selection == nil, let first = lists.first { selection = .list(first.id) }
        if case .list(let id)? = selection, !lists.contains(where: { $0.id == id }) {
            selection = lists.first.map { .list($0.id) }
        }
        if let sel = selectedTaskId, task(sel) == nil { selectedTaskId = nil }
    }

    var currentListId: String? {
        if case .list(let id)? = selection { return id }
        return nil
    }

    var defaultListId: String? { currentListId ?? lists.first?.id }

    func task(_ id: String) -> TaskItem? {
        for tasks in tasksByList.values { if let t = tasks.first(where: { $0.id == id }) { return t } }
        return nil
    }

    func sortMode(for listId: String) -> SortMode {
        SortMode(rawValue: UserDefaults.standard.string(forKey: "sort.\(listId)") ?? "") ?? .myOrder
    }

    func setSortMode(_ mode: SortMode, for listId: String) {
        UserDefaults.standard.set(mode.rawValue, forKey: "sort.\(listId)")
        objectWillChange.send()
    }

    /// Offene Aufgaben einer Liste in Anzeige-Reihenfolge (mit Unteraufgaben).
    func openRows(listId: String) -> [TaskRowItem] {
        let all = tasksByList[listId] ?? []
        let open = all.filter { !$0.isCompleted }
        let ids = Set(open.map(\.id))
        let parents = open.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
        let sortedParents: [TaskItem]
        switch sortMode(for: listId) {
        case .myOrder:
            sortedParents = parents.sorted { $0.sortKey < $1.sortKey }
        case .date:
            sortedParents = parents.sorted { a, b in
                switch (a.dueDate, b.dueDate) {
                case let (x?, y?): return x == y ? (a.dueMinutes ?? 0) < (b.dueMinutes ?? 0) : x < y
                case (nil, _?): return false
                case (_?, nil): return true
                default: return a.sortKey < b.sortKey
                }
            }
        }
        var rows: [TaskRowItem] = []
        for p in sortedParents {
            rows.append(TaskRowItem(task: p, depth: 0))
            for c in open.filter({ $0.parentId == p.id }).sorted(by: { $0.sortKey < $1.sortKey }) {
                rows.append(TaskRowItem(task: c, depth: 1))
            }
        }
        return rows
    }

    func completedTasks(listId: String) -> [TaskItem] {
        (tasksByList[listId] ?? []).filter(\.isCompleted)
            .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    func openCount(listId: String) -> Int {
        (tasksByList[listId] ?? []).filter { !$0.isCompleted }.count
    }

    /// Alle offenen Aufgaben mit Datum, gruppiert für die Ansicht „Geplant“.
    func plannedGroups() -> [(title: String, tasks: [TaskItem])] {
        let open = tasksByList.values.joined().filter { !$0.isCompleted && $0.dueDate != nil }
            .sorted { ($0.dueDate!, $0.dueMinutes ?? -1) < ($1.dueDate!, $1.dueMinutes ?? -1) }
        let today = DayDate.today
        let tomorrow = today.adding(days: 1)
        var groups: [(String, [TaskItem])] = []
        func add(_ title: String, _ t: TaskItem) {
            if groups.last?.0 == title { groups[groups.count - 1].1.append(t) } else { groups.append((title, [t])) }
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "de_DE")
        fmt.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        for t in open {
            let d = t.dueDate!
            if d < today { add("Überfällig", t) }
            else if d == today { add("Heute", t) }
            else if d == tomorrow { add("Morgen", t) }
            else { add(fmt.string(from: d.date()), t) }
        }
        return groups.map { (title: $0.0, tasks: $0.1) }
    }

    func todayAndOverdue() -> [TaskItem] {
        tasksByList.values.joined().filter { !$0.isCompleted && ($0.dueDate.map { $0 <= .today } ?? false) }
            .sorted { ($0.dueDate!, $0.dueMinutes ?? -1) < ($1.dueDate!, $1.dueMinutes ?? -1) }
    }

    func listTitle(_ id: String) -> String { lists.first(where: { $0.id == id })?.title ?? "" }

    func reveal(taskId: String) {
        guard let t = store.task(id: taskId) else { return }
        selection = .list(t.listId)
        selectedTaskId = t.id
        showMainWindow()
    }

    func showMainWindow() {
        NSApp.activate()
        if let open = openMainWindow {
            open() // öffnet das Fenster bzw. holt das vorhandene nach vorn
        } else if let window = NSApp.windows.first(where: { ($0.identifier?.rawValue ?? "").hasPrefix("main") && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func handle(url: URL) {
        switch DeepLink.parse(url) {
        case .task(let id)?: reveal(taskId: id)
        case .list(let id)?:
            selection = .list(id)
            showMainWindow()
        case nil: break
        }
    }
}

extension DayDate {
    /// Kurzform für Chips: „Heute“, „Morgen“, „Gestern“, „Mo., 3. Dez.“
    var relativeLabel: String {
        let today = DayDate.today
        if self == today { return "Heute" }
        if self == today.adding(days: 1) { return "Morgen" }
        if self == today.adding(days: -1) { return "Gestern" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "de_DE")
        fmt.setLocalizedDateFormatFromTemplate(year == today.year ? "EEEdMMM" : "EEEdMMMyyyy")
        return fmt.string(from: date())
    }
}
