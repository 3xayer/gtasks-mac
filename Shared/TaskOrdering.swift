import Foundation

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

/// Gemeinsame Sortierlogik für App und Widget.
enum TaskOrdering {
    /// Offene Aufgaben einer Liste: Hauptaufgaben in der gewählten Reihenfolge, Unteraufgaben darunter.
    static func openRows(_ all: [TaskItem], mode: SortMode) -> [TaskRowItem] {
        let open = all.filter { !$0.isCompleted }
        let ids = Set(open.map(\.id))
        let parents = open.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
        let sortedParents: [TaskItem]
        switch mode {
        case .myOrder: sortedParents = parents.sorted { $0.sortKey < $1.sortKey }
        case .date: sortedParents = parents.sorted(by: dueFirst)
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

    /// Frühestes Datum zuerst, Aufgaben ohne Datum ans Ende (dort in „Meine Reihenfolge“).
    static func dueFirst(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch (a.dueDate, b.dueDate) {
        case let (x?, y?):
            if x != y { return x < y }
            if a.dueMinutes != b.dueMinutes { return (a.dueMinutes ?? -1) < (b.dueMinutes ?? -1) }
            return a.sortKey < b.sortKey
        case (nil, _?): return false
        case (_?, nil): return true
        default: return a.sortKey < b.sortKey
        }
    }
}

extension TaskStore {
    /// Sortierung pro Liste – in der gemeinsamen Datenbank, damit das Widget „Wie in der App“ sortieren kann.
    func sortMode(listId: String) -> SortMode {
        SortMode(rawValue: meta("sort.\(listId)") ?? "") ?? .myOrder
    }

    func setSortMode(_ mode: SortMode, listId: String) {
        setMeta("sort.\(listId)", mode.rawValue)
    }
}

extension DayDate {
    /// Kurzform: „Heute“, „Morgen“, „Gestern“, „Mo., 3. Dez.“ – mit Jahr, wenn es nicht das aktuelle ist.
    var relativeLabel: String {
        let today = DayDate.today
        if self == today { return "Heute" }
        if self == today.adding(days: 1) { return "Morgen" }
        if self == today.adding(days: -1) { return "Gestern" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "de_DE")
        fmt.setLocalizedDateFormatFromTemplate(year == today.year ? "EEEdMMM" : "EEEdMMMyy")
        return fmt.string(from: date())
    }
}
