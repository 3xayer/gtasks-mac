import SwiftUI

struct TaskDetailView: View {
    let task: TaskItem
    @EnvironmentObject private var model: AppModel

    @State private var title: String
    @State private var notes: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var hasTime: Bool
    @State private var time: Date
    @State private var newSubtask = ""
    @FocusState private var titleFocused: Bool

    init(task: TaskItem) {
        self.task = task
        _title = State(initialValue: task.title)
        _notes = State(initialValue: task.notes)
        _hasDate = State(initialValue: task.dueDate != nil)
        _date = State(initialValue: task.dueDate?.date() ?? Date())
        _hasTime = State(initialValue: task.dueMinutes != nil)
        _time = State(initialValue: (task.dueDate ?? .today).date(minutes: task.dueMinutes ?? 9 * 60))
    }

    var body: some View {
        Form {
            Section {
                TextField("Titel", text: $title, axis: .vertical)
                    .font(.title3.weight(.medium))
                    .focused($titleFocused)
                    .onChange(of: title) { _, v in save { $0.title = v } }
                TextField("Details hinzufügen", text: $notes, axis: .vertical)
                    .lineLimit(3...12)
                    .onChange(of: notes) { _, v in save { $0.notes = v } }
            }

            Section("Fälligkeit") {
                Toggle("Datum", isOn: $hasDate)
                    .onChange(of: hasDate) { _, _ in saveDue() }
                if hasDate {
                    DatePicker("Am", selection: $date, displayedComponents: .date)
                        .datePickerStyle(.field)
                        .onChange(of: date) { _, _ in saveDue() }
                    Toggle("Uhrzeit", isOn: $hasTime)
                        .onChange(of: hasTime) { _, _ in saveDue() }
                    if hasTime {
                        DatePicker("Um", selection: $time, displayedComponents: .hourAndMinute)
                            .onChange(of: time) { _, _ in saveDue() }
                        Text("Google speichert über die API nur das Datum. Die Uhrzeit gilt für Mac-Mitteilungen und Apple Erinnerungen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Liste") {
                Picker("Liste", selection: Binding(get: { task.listId }, set: { newList in
                    model.store.updateTask(id: task.id) { $0.listId = newList; $0.parentId = nil }
                })) {
                    ForEach(model.lists) { Text($0.title).tag($0.id) }
                }
                .labelsHidden()
            }

            if task.parentId == nil {
                Section("Unteraufgaben") {
                    ForEach(subtasks) { sub in
                        HStack {
                            Button {
                                model.store.toggleCompleted(id: sub.id)
                            } label: {
                                Image(systemName: sub.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(sub.isCompleted ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                            Text(sub.title.isEmpty ? "(Ohne Titel)" : sub.title)
                                .strikethrough(sub.isCompleted)
                                .foregroundStyle(sub.isCompleted ? .secondary : .primary)
                            Spacer()
                            Button { model.selectedTaskId = sub.id } label: { Image(systemName: "chevron.right") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                    TextField("Unteraufgabe hinzufügen", text: $newSubtask)
                        .onSubmit {
                            let t = newSubtask.trimmingCharacters(in: .whitespaces)
                            guard !t.isEmpty else { return }
                            model.store.createTask(listId: task.listId, title: t, parentId: task.id)
                            newSubtask = ""
                        }
                }
            } else if let parent = model.task(task.parentId!) {
                Section("Unteraufgabe von") {
                    Button(parent.title) { model.selectedTaskId = parent.id }
                        .buttonStyle(.link)
                }
            }

            Section {
                HStack {
                    if let link = task.webViewLink, let url = URL(string: link) {
                        Link(destination: url) { Label("In Google Tasks öffnen", systemImage: "safari") }
                    }
                    Spacer()
                    Button(role: .destructive) {
                        model.store.deleteTask(id: task.id)
                        model.selectedTaskId = nil
                    } label: {
                        Label("Löschen", systemImage: "trash")
                    }
                }
                if task.googleId == nil {
                    Label("Noch nicht mit Google synchronisiert", systemImage: "icloud.slash")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if task.title.isEmpty { titleFocused = true } }
    }

    private var subtasks: [TaskItem] {
        (model.tasksByList[task.listId] ?? []).filter { $0.parentId == task.id }
            .sorted { ($0.isCompleted ? 1 : 0, $0.sortKey) < ($1.isCompleted ? 1 : 0, $1.sortKey) }
    }

    private func save(_ change: @escaping (inout TaskItem) -> Void) {
        model.store.updateTask(id: task.id, change)
    }

    private func saveDue() {
        let day = hasDate ? DayDate(date: date) : nil
        let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
        let minutes = hasDate && hasTime ? (comps.hour ?? 0) * 60 + (comps.minute ?? 0) : nil
        save {
            $0.dueDate = day
            $0.dueMinutes = minutes
        }
    }
}
