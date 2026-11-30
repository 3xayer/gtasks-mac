import SwiftUI

struct TaskListView: View {
    let listId: String
    @EnvironmentObject private var model: AppModel
    @State private var newTitle = ""
    @State private var showCompleted = false
    @FocusState private var addFocused: Bool

    var body: some View {
        let rows = model.openRows(listId: listId)
        let completed = model.completedTasks(listId: listId)
        let sortMode = model.sortMode(for: listId)

        List(selection: $model.selectedTaskId) {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                TextField("Aufgabe hinzufügen", text: $newTitle)
                    .textFieldStyle(.plain)
                    .focused($addFocused)
                    .onSubmit(addTask)
            }
            .padding(.vertical, 4)
            .selectionDisabled()

            ForEach(rows) { row in
                TaskRow(task: row.task, depth: row.depth)
                    .tag(row.task.id)
                    .contextMenu { TaskContextMenu(task: row.task) }
            }
            .onMove(perform: sortMode == .myOrder ? { move(rows: rows, from: $0, to: $1) } : nil)

            if rows.isEmpty {
                Text(completed.isEmpty ? "Noch keine Aufgaben" : "Alle Aufgaben erledigt 🎉")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .selectionDisabled()
            }

            if !completed.isEmpty {
                Section(isExpanded: $showCompleted) {
                    ForEach(completed) { task in
                        TaskRow(task: task, depth: 0)
                            .tag(task.id)
                            .contextMenu { TaskContextMenu(task: task) }
                    }
                } header: {
                    Text("Erledigt (\(completed.count))")
                }
            }
        }
        .listStyle(.inset)
        .navigationTitle(model.listTitle(listId))
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Sortieren nach", selection: Binding(get: { sortMode },
                                                                set: { model.setSortMode($0, for: listId) })) {
                        ForEach(SortMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Erledigte Aufgaben löschen") { model.store.clearCompleted(listId: listId) }
                        .disabled(completed.isEmpty)
                } label: {
                    Label("Optionen", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .onDeleteCommand {
            if let id = model.selectedTaskId { model.store.deleteTask(id: id) }
        }
        .onChange(of: model.focusNewTask) { _, focus in
            if focus { addFocused = true; model.focusNewTask = false }
        }
    }

    private func addTask() {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        model.store.createTask(listId: listId, title: title)
        newTitle = ""
        addFocused = true
    }

    /// Drag & Drop: Hauptaufgaben bleiben Hauptaufgaben; Unteraufgaben können unter eine andere Hauptaufgabe wandern.
    private func move(rows: [TaskRowItem], from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        let moved = rows[from]
        var arranged = rows
        arranged.move(fromOffsets: source, toOffset: destination)
        guard let newIndex = arranged.firstIndex(where: { $0.id == moved.id }) else { return }
        let above = arranged[..<newIndex].filter { $0.task.parentId != moved.id }

        if moved.depth == 0 || moved.task.parentId == nil {
            // Vorgänger = nächste Hauptaufgabe darüber
            let prevTop = above.last.map { $0.depth == 0 ? $0.task.id : ($0.task.parentId ?? $0.task.id) }
            model.store.moveTask(id: moved.id, toParent: nil, after: prevTop == moved.id ? nil : prevTop)
        } else {
            guard let prev = above.last else {
                model.store.moveTask(id: moved.id, toParent: nil, after: nil)
                return
            }
            if prev.depth == 0 {
                model.store.moveTask(id: moved.id, toParent: prev.task.id, after: nil)
            } else {
                model.store.moveTask(id: moved.id, toParent: prev.task.parentId, after: prev.task.id)
            }
        }
    }
}

struct TaskRow: View {
    let task: TaskItem
    var depth: Int = 0
    var listTitle: String?
    @EnvironmentObject private var model: AppModel
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                model.store.toggleCompleted(id: task.id)
            } label: {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : (hovering ? "checkmark.circle" : "circle"))
                    .font(.title3)
                    .foregroundStyle(task.isCompleted ? Color.accentColor : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(task.isCompleted ? "Als nicht erledigt markieren" : "Als erledigt markieren")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title.isEmpty ? "(Ohne Titel)" : task.title)
                    .strikethrough(task.isCompleted)
                    .foregroundStyle(task.isCompleted ? .secondary : .primary)
                if !task.notes.isEmpty {
                    Text(task.notes)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if task.dueDate != nil || listTitle != nil {
                    HStack(spacing: 6) {
                        if task.dueDate != nil { DueChip(task: task) }
                        if let listTitle {
                            Text(listTitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(depth) * 26)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct DueChip: View {
    let task: TaskItem

    var body: some View {
        if let due = task.dueDate {
            HStack(spacing: 3) {
                Image(systemName: task.dueMinutes != nil ? "clock" : "calendar")
                Text(due.relativeLabel + (task.dueMinutes.map { ", \($0.timeOfDayString)" } ?? ""))
            }
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().strokeBorder(color.opacity(0.5)))
            .foregroundStyle(color)
        }
    }

    private var color: Color {
        if task.isCompleted { return .secondary }
        return task.isOverdue ? .red : (task.dueDate == .today ? .accentColor : .secondary)
    }
}

struct TaskContextMenu: View {
    let task: TaskItem
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button(task.isCompleted ? "Als nicht erledigt markieren" : "Als erledigt markieren") {
            model.store.toggleCompleted(id: task.id)
        }
        Menu("Fällig") {
            Button("Heute") { setDue(.today) }
            Button("Morgen") { setDue(DayDate.today.adding(days: 1)) }
            Button("Nächste Woche") { setDue(DayDate.today.adding(days: 7)) }
            Divider()
            Button("Datum entfernen") { setDue(nil) }
        }
        if task.parentId == nil && !task.isCompleted {
            Button("Unteraufgabe hinzufügen") {
                let sub = model.store.createTask(listId: task.listId, title: "", parentId: task.id)
                model.selectedTaskId = sub.id
            }
        }
        Menu("In Liste verschieben") {
            ForEach(model.lists.filter { $0.id != task.listId }) { list in
                Button(list.title) {
                    model.store.updateTask(id: task.id) { $0.listId = list.id; $0.parentId = nil }
                }
            }
        }
        if let link = task.webViewLink, let url = URL(string: link) {
            Link("In Google Tasks öffnen", destination: url)
        }
        Divider()
        Button("Löschen", role: .destructive) { model.store.deleteTask(id: task.id) }
    }

    private func setDue(_ day: DayDate?) {
        model.store.updateTask(id: task.id) {
            $0.dueDate = day
            if day == nil { $0.dueMinutes = nil }
        }
    }
}

struct PlannedView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let groups = model.plannedGroups()
        List(selection: $model.selectedTaskId) {
            if groups.isEmpty {
                Text("Keine Aufgaben mit Datum").foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.tasks) { task in
                        TaskRow(task: task, listTitle: model.listTitle(task.listId))
                            .tag(task.id)
                            .contextMenu { TaskContextMenu(task: task) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .navigationTitle("Geplant")
        .onDeleteCommand {
            if let id = model.selectedTaskId { model.store.deleteTask(id: id) }
        }
    }
}
