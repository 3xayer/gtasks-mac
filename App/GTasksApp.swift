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
        AppearanceSettings.applyDockPolicy()
        Self.hideWindowOnLaunch = Self.launchedAsLoginItem()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.launchedAsLoginItem() { Self.hideWindowOnLaunch = true }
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
    static let showInDockKey = "showInDock"
    static let showMenuBarIconKey = "showMenuBarIcon"

    static var showInDock: Bool { UserDefaults.standard.object(forKey: showInDockKey) as? Bool ?? true }

    /// Ohne Dock-Symbol läuft GTasks als reine Menüleisten-App weiter (Sync, Mitteilungen, Widgets).
    static func applyDockPolicy() {
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Beim Umschalten verliert die App den Fokus – offene Fenster wieder nach vorn holen
        DispatchQueue.main.async {
            NSApp.activate()
            NSApp.windows.filter(\.isVisible).forEach { $0.orderFrontRegardless() }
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
