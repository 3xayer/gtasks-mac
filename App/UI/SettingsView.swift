import AuthenticationServices
import EventKit
import SwiftUI
import UserNotifications

struct SettingsView: View {
    var body: some View {
        TabView {
            AccountSettings().tabItem { Label("Konto", systemImage: "person.crop.circle") }
            GeneralSettings().tabItem { Label("Allgemein", systemImage: "gearshape") }
            NotificationSettings().tabItem { Label("Mitteilungen", systemImage: "bell") }
            RemindersSettings().tabItem { Label("Erinnerungen", systemImage: "checklist") }
        }
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

struct AccountSettings: View {
    @EnvironmentObject private var auth: GoogleAuth
    @EnvironmentObject private var sync: SyncCoordinator
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var error: String?
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            if auth.isSignedIn {
                LabeledContent("Angemeldet als", value: auth.email ?? "Google-Konto")
                if let last = sync.lastSync {
                    LabeledContent("Letzter Sync", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if let err = sync.lastError {
                    Text(err).foregroundStyle(.red).font(.callout)
                }
                Button("Abmelden …", role: .destructive) { confirmSignOut = true }
            } else {
                TextField("OAuth-Client-ID", text: $auth.clientId, prompt: Text("…apps.googleusercontent.com"))
                Button("Mit Google anmelden") {
                    Task {
                        do {
                            try await auth.signIn(using: webAuth)
                            sync.scheduleSync(delay: 0, full: true)
                        } catch { self.error = error.localizedDescription }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Abmelden?", isPresented: $confirmSignOut) {
            Button("Abmelden und lokale Daten entfernen", role: .destructive) {
                auth.signOut()
                TaskStore.shared.reset()
            }
        } message: {
            Text("Deine Aufgaben bleiben in Google Tasks und Apple Erinnerungen erhalten.")
        }
    }
}

struct GeneralSettings: View {
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @AppStorage("showDockBadge") private var showDockBadge = true
    @AppStorage(AppearanceSettings.keepInDockKey) private var keepInDock = false
    @AppStorage(AppearanceSettings.showMenuBarIconKey) private var showMenuBarIcon = true

    var body: some View {
        Form {
            Section {
                Toggle("Bei der Anmeldung starten", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, v in
                        LaunchAtLogin.set(v)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }
                Text("Beim Autostart öffnet sich kein Fenster – GTasks läuft dann im Hintergrund.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Darstellung") {
                Toggle("Symbol in der Menüleiste anzeigen", isOn: $showMenuBarIcon)
                    .onChange(of: showMenuBarIcon) { _, _ in AppearanceSettings.applyDockPolicy() }
                Toggle("Im Dock behalten, wenn das Fenster geschlossen ist", isOn: $keepInDock)
                    .disabled(!showMenuBarIcon)
                    .onChange(of: keepInDock) { _, _ in AppearanceSettings.applyDockPolicy() }
                Text(showMenuBarIcon
                     ? "Solange das Fenster offen oder minimiert ist, steht GTasks im Dock. Nach dem Schließen läuft es in der Menüleiste weiter."
                     : "Ohne Menüleisten-Symbol bleibt GTasks immer im Dock, damit es sich wieder öffnen lässt.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Anzahl fälliger Aufgaben im Dock anzeigen", isOn: $showDockBadge)
                    .onChange(of: showDockBadge) { _, _ in sync.refreshDerivedState() }
            }
            Section("Synchronisation") {
            Picker("Mit Google abgleichen", selection: $sync.syncInterval) {
                Text("jede Minute").tag(TimeInterval(60))
                Text("alle 2 Minuten").tag(TimeInterval(120))
                Text("alle 5 Minuten").tag(TimeInterval(300))
                Text("alle 15 Minuten").tag(TimeInterval(900))
            }
            Text("GTasks läuft nach dem Schließen des Fensters weiter, damit Sync, Mitteilungen und Widgets funktionieren. Google bietet keine Push-Benachrichtigungen – Änderungen aus Google werden daher im gewählten Intervall abgefragt, lokale Änderungen sofort hochgeladen.")
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct NotificationSettings: View {
    @EnvironmentObject private var sync: SyncCoordinator
    @AppStorage("notificationsEnabled") private var enabled = true
    @AppStorage("notifyAllDay") private var notifyAllDay = true
    @AppStorage("allDayMinutes") private var allDayMinutes = 9 * 60
    @State private var status: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Form {
            Toggle("Mitteilungen für fällige Aufgaben", isOn: $enabled)
            if enabled {
                Toggle("Auch für Aufgaben ohne Uhrzeit", isOn: $notifyAllDay)
                if notifyAllDay {
                    DatePicker("Uhrzeit für ganztägige Aufgaben", selection: Binding(
                        get: { DayDate.today.date(minutes: allDayMinutes) },
                        set: {
                            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                            allDayMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                        }), displayedComponents: .hourAndMinute)
                }
                switch status {
                case .denied:
                    HStack {
                        Text("Mitteilungen sind in den Systemeinstellungen deaktiviert.").foregroundStyle(.orange)
                        Button("Öffnen") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    }
                case .notDetermined:
                    Button("Mitteilungen erlauben") {
                        Task { _ = await NotificationScheduler.shared.requestAuthorization(); await refresh() }
                    }
                default:
                    EmptyView()
                }
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onChange(of: enabled) { _, _ in sync.refreshDerivedState() }
        .onChange(of: notifyAllDay) { _, _ in sync.refreshDerivedState() }
        .onChange(of: allDayMinutes) { _, _ in sync.refreshDerivedState() }
    }

    private func refresh() async { status = await NotificationScheduler.shared.authorizationStatus() }
}

struct RemindersSettings: View {
    @EnvironmentObject private var sync: SyncCoordinator
    @State private var status = RemindersSync.authorizationStatus

    var body: some View {
        Form {
            Toggle("Mit Apple Erinnerungen synchronisieren", isOn: Binding(
                get: { sync.remindersEnabled },
                set: { on in
                    if on && status != .fullAccess {
                        Task {
                            _ = await sync.reminders.requestAccess()
                            status = RemindersSync.authorizationStatus
                            sync.remindersEnabled = status == .fullAccess
                        }
                    } else {
                        sync.remindersEnabled = on
                    }
                }))
            if status == .denied || status == .restricted {
                HStack {
                    Text("Zugriff auf Erinnerungen wurde verweigert.").foregroundStyle(.orange)
                    Button("Systemeinstellungen") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("So funktioniert es").font(.headline)
                Text("• Jede Google-Liste wird als gleichnamige Liste in Erinnerungen angelegt und in beide Richtungen abgeglichen (Titel, Notizen, Datum, Uhrzeit, erledigt).")
                Text("• Erinnerungen mit Datum erscheinen automatisch auch in der Kalender-App und über iCloud auf iPhone/iPad.")
                Text("• Neue Listen bitte in GTasks anlegen – andere Erinnerungslisten werden nicht angefasst.")
                Text("• Unteraufgaben erscheinen in Erinnerungen als normale Einträge.")
                Text("• Der Abgleich läuft nur, solange GTasks auf diesem Mac geöffnet ist.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear { status = RemindersSync.authorizationStatus }
    }
}
