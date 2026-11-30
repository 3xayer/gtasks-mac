import ServiceManagement
import SwiftUI

@main
struct GTasksApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var auth = GoogleAuth.shared
    @StateObject private var sync = SyncCoordinator.shared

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

        MenuBarExtra {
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
    func applicationDidFinishLaunching(_ notification: Notification) {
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
