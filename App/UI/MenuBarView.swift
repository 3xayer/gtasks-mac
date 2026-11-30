import SwiftUI

/// Kompakte Ansicht in der Menüleiste: Schnelleingabe + Heute/Überfällig.
struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: SyncCoordinator
    @EnvironmentObject private var auth: GoogleAuth
    @State private var quickTitle = ""
    @State private var targetListId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Heute").font(.headline)
                Spacer()
                SyncStatusButton().buttonStyle(.borderless)
            }

            HStack(spacing: 6) {
                TextField("Neue Aufgabe …", text: $quickTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Picker("", selection: Binding(get: { targetListId ?? model.defaultListId ?? "" },
                                              set: { targetListId = $0 })) {
                    ForEach(model.lists) { Text($0.title).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 110)
            }

            Divider()

            let tasks = model.todayAndOverdue()
            if tasks.isEmpty {
                Text("Nichts fällig 🎉")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(tasks) { task in
                            HStack(alignment: .firstTextBaseline) {
                                Button {
                                    model.store.toggleCompleted(id: task.id)
                                } label: {
                                    Image(systemName: "circle").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(task.title).lineLimit(2)
                                    HStack(spacing: 6) {
                                        DueChip(task: task)
                                        Text(model.listTitle(task.listId)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.reveal(taskId: task.id) }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }

            Divider()
            HStack {
                Button("GTasks öffnen") { model.showMainWindow() }
                Spacer()
                SettingsLink { Text("Einstellungen …") }
                Button("Beenden") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(12)
        .frame(width: 340)
    }

    private func add() {
        let t = quickTitle.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let list = targetListId ?? model.defaultListId else { return }
        model.store.createTask(listId: list, title: t, dueDate: .today)
        quickTitle = ""
    }
}
