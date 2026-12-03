import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var auth: GoogleAuth
    @EnvironmentObject private var sync: SyncCoordinator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if auth.isSignedIn || !model.lists.isEmpty {
                MainView()
            } else {
                OnboardingView()
            }
        }
        .onAppear {
            model.openMainWindow = { openWindow(id: "main") }
            // Autostart: nur Menüleiste, kein Fenster (nicht beim allerersten Start ohne Anmeldung)
            if AppDelegate.hideWindowOnLaunch && auth.isSignedIn {
                AppDelegate.hideWindowOnLaunch = false
                dismissWindow(id: "main")
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var showNewList = false

    var body: some View {
        NavigationSplitView {
            SidebarView(showNewList: $showNewList)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            Group {
                switch model.selection {
                case .planned?:
                    PlannedView()
                case .list(let id)?:
                    TaskListView(listId: id)
                        .id(id)
                case nil:
                    ContentUnavailableView("Keine Liste", systemImage: "checklist",
                                           description: Text("Lege links eine Liste an."))
                }
            }
            .inspector(isPresented: Binding(get: { model.selectedTaskId != nil },
                                            set: { if !$0 { model.selectedTaskId = nil } })) {
                if let id = model.selectedTaskId, let task = model.task(id) {
                    TaskDetailView(task: task)
                        .id(id)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SyncStatusButton()
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink {
                    Label("Einstellungen", systemImage: "gearshape")
                }
                .help("Einstellungen (⌘,)")
            }
        }
        .sheet(isPresented: $showNewList) { NewListSheet() }
        .onReceive(NotificationCenter.default.publisher(for: .showNewListSheet)) { _ in showNewList = true }
    }
}

struct SyncStatusButton: View {
    @EnvironmentObject private var sync: SyncCoordinator

    var body: some View {
        Button {
            sync.scheduleSync(delay: 0, full: true)
        } label: {
            if sync.isSyncing {
                ProgressView().controlSize(.small)
            } else if sync.lastError != nil {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.orange)
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
        .help(helpText)
        .disabled(sync.isSyncing)
    }

    private var helpText: String {
        if let err = sync.lastError { return "Sync-Fehler: \(err)" }
        if let last = sync.lastSync {
            return "Zuletzt synchronisiert: \(last.formatted(date: .omitted, time: .shortened))"
        }
        return "Jetzt synchronisieren"
    }
}

struct NewListSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Neue Liste").font(.headline)
            TextField("Name", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Erstellen", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func create() {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let list = model.store.createList(title: t)
        model.reload()
        model.selection = .list(list.id)
        dismiss()
    }
}
