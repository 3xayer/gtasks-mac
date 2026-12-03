import ServiceManagement
import SwiftUI

@main
struct GTasksApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var auth = GoogleAuth.shared
    @StateObject private var sync = SyncCoordinator.shared
    @AppStorage(AppearanceSettings.showMenuBarIconKey) private var showMenuBarIcon = true

    var body: some Scene {
        Window("GTasks", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(auth)
                .environmentObject(sync)
                .frame(minWidth: 760, minHeight: 480)
                .onOpenURL { model.handle(url: $0) }
        }
        .defaultSize(width: 1000, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Neue Aufgabe") { model.focusNewTask = true }
                    .keyboardShortcut("n")
                Button("Neue Liste …") { NotificationCenter.default.post(name: .showNewListSheet, object: nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button("Jetzt synchronisieren") { sync.scheduleSync(delay: 0, full: true) }
                    .keyboardShortcut("r")
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarView()
                .environmentObject(model)
                .environmentObject(auth)
                .environmentObject(sync)
        } label: {
            Image(systemName: "checklist")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(auth)
                .environmentObject(sync)
        }
    }
}

extension Notification.Name {
    static let showNewListSheet = Notification.Name("ShowNewListSheet")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Beim Autostart (Anmeldung) nur in der Menüleiste starten, ohne Fenster.
    static var hideWindowOnLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Das Hauptfenster öffnet gleich – bis dahin wie gewohnt mit Dock-Symbol starten
        AppearanceSettings.applyDockPolicy(assumeWindowOpen: true)
        Self.hideWindowOnLaunch = Self.launchedAsLoginItem()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.launchedAsLoginItem() { Self.hideWindowOnLaunch = true }
        observeWindowsForDockPolicy()
        Task { @MainActor in
            NotificationScheduler.shared.setUp()
            SyncCoordinator.shared.start()
            if NotificationScheduler.Settings.enabled {
                _ = await NotificationScheduler.shared.requestAuthorization()
                SyncCoordinator.shared.refreshDerivedState()
            }
        }
    }

    /// App läuft nach dem Schließen des Fensters in der Menüleiste weiter (Sync + Mitteilungen).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Dock-Symbol ein-/ausblenden, sobald ein Fenster geöffnet oder geschlossen wird.
    private func observeWindowsForDockPolicy() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            AppearanceSettings.applyDockPolicy()
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // Bei willClose ist das Fenster noch sichtbar – erst danach neu bewerten
            DispatchQueue.main.async { AppearanceSettings.applyDockPolicy() }
        }
        // Falls beim Start gar kein Fenster aufgeht (z. B. Autostart), Dock-Symbol wieder entfernen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppearanceSettings.applyDockPolicy() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in AppModel.shared.showMainWindow() } }
        return true
    }

    /// Erkennt den Start als Anmeldeobjekt: über das Apple Event von launchd oder – als Rückfall –
    /// wenn der Autostart aktiv ist und der Mac gerade erst hochgefahren bzw. der Nutzer angemeldet wurde.
    private static func launchedAsLoginItem() -> Bool {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        return LaunchAtLogin.isEnabled && ProcessInfo.processInfo.systemUptime < 180
    }
}

enum AppearanceSettings {
    static let keepInDockKey = "keepInDockWhenClosed"
    static let showMenuBarIconKey = "showMenuBarIcon"

    static var keepInDock: Bool { UserDefaults.standard.bool(forKey: keepInDockKey) }
    static var showMenuBarIcon: Bool { UserDefaults.standard.object(forKey: showMenuBarIconKey) as? Bool ?? true }

    /// Offene „echte“ Fenster (Hauptfenster, Einstellungen), auch minimierte – nicht das Menüleisten-Panel.
    static var hasOpenWindow: Bool {
        // Minimierte Fenster einzeln prüfen: AppKit meldet für sie canBecomeMain == false
        NSApp.windows.contains { $0.isMiniaturized || ($0.isVisible && $0.canBecomeMain) }
    }

    /// Solange ein Fenster offen oder minimiert ist, steht GTasks im Dock. Nach dem Schließen läuft es
    /// als reine Menüleisten-App weiter (Sync, Mitteilungen, Widgets) – außer der Nutzer will es im Dock
    /// behalten oder das Menüleisten-Symbol ist aus (sonst gäbe es keinen Weg zurück ins Fenster).
    static func applyDockPolicy(assumeWindowOpen: Bool = false) {
        let wantsDock = assumeWindowOpen || hasOpenWindow || keepInDock || !showMenuBarIcon
        let policy: NSApplication.ActivationPolicy = wantsDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Beim Umschalten verliert die App den Fokus – offene Fenster wieder nach vorn holen
        let visible = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
        guard !visible.isEmpty else { return }
        DispatchQueue.main.async {
            NSApp.activate()
            visible.forEach { $0.orderFrontRegardless() }
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("GTasks: Login-Item konnte nicht geändert werden: \(error)")
        }
    }
}
