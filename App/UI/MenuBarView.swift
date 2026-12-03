import SwiftUI

/// Kompakte Ansicht in der Menüleiste: Schnelleingabe + Heute/Überfällig.
struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: SyncCoordinator
    @EnvironmentObject private var auth: GoogleAuth
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var quickTitle = ""
    @State private var targetListId: String?
    /// Höhe der Aufgabenliste: Ein ScrollView fällt im Menüleisten-Fenster sonst auf Höhe 0 zusammen.
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Heute").font(.headline)
                Spacer()
                SyncStatusButton().buttonStyle(MenuBarButtonStyle())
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
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                }
                .frame(height: min(listHeight, 320))
            }

            Divider()
            HStack(spacing: 6) {
                Button { model.showMainWindow() } label: {
                    Label("GTasks öffnen", systemImage: "macwindow")
                }
                .help("Hauptfenster öffnen")
                Spacer()
                Button {
                    // Ohne Dock-Symbol ist GTasks nicht aktiv – sonst öffnet sich das Fenster hinter anderen Apps
                    dismiss()
                    NSApp.activate()
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Einstellungen …")
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .help("GTasks beenden")
            }
            .buttonStyle(MenuBarButtonStyle())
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

/// Weiche Kapsel-Knöpfe wie im Kontrollzentrum: dezenter Hintergrund, kräftiger beim Überfahren/Drücken.
struct MenuBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(minWidth: 30, minHeight: 28)
                .background(
                    Capsule(style: .continuous)
                        .fill(.primary.opacity(configuration.isPressed ? 0.2 : isHovering ? 0.13 : 0.07))
                )
                .contentShape(Capsule(style: .continuous))
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { isHovering = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
    }
}
