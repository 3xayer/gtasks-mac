import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showNewList: Bool
    @State private var renaming: TaskList?
    @State private var renameText = ""
    @State private var deleting: TaskList?

    var body: some View {
        List(selection: $model.selection) {
            Section {
                Label("Geplant", systemImage: "calendar")
                    .badge(model.plannedGroups().reduce(0) { $0 + $1.tasks.count })
                    .tag(SidebarItem.planned)
            }
            Section("Listen") {
                ForEach(model.lists) { list in
                    Label(list.title, systemImage: "list.bullet")
                        .badge(model.openCount(listId: list.id))
                        .tag(SidebarItem.list(list.id))
                        .contextMenu {
                            Button("Umbenennen …") {
                                renameText = list.title
                                renaming = list
                            }
                            Button("Erledigte löschen") { model.store.clearCompleted(listId: list.id) }
                            Divider()
                            Button("Liste löschen …", role: .destructive) { deleting = list }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button {
                showNewList = true
            } label: {
                Label("Neue Liste", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
        .alert("Liste umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Abbrechen", role: .cancel) {}
            Button("Umbenennen") {
                if let list = renaming, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.store.renameList(id: list.id, title: renameText.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        .confirmationDialog("„\(deleting?.title ?? "")“ löschen?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Liste und alle Aufgaben löschen", role: .destructive) {
                if let list = deleting { model.store.deleteList(id: list.id) }
            }
        } message: {
            Text("Die Liste wird auch in Google Tasks und Apple Erinnerungen gelöscht.")
        }
    }
}
