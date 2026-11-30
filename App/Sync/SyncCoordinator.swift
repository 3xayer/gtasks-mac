import AppKit
import EventKit
import Foundation
import WidgetKit

/// Steuert, wann synchronisiert wird: beim Start, periodisch, nach lokalen Änderungen (entprellt),
/// nach Änderungen in Erinnerungen, nach Widget-Aktionen und nach dem Aufwachen.
@MainActor
final class SyncCoordinator: ObservableObject {
    static let shared = SyncCoordinator()

    @Published private(set) var isSyncing = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published var remindersEnabled: Bool {
        didSet {
            UserDefaults.standard.set(remindersEnabled, forKey: "remindersEnabled")
            if remindersEnabled { scheduleSync(delay: 0) }
        }
    }
    @Published var syncInterval: TimeInterval {
        didSet {
            UserDefaults.standard.set(syncInterval, forKey: "syncInterval")
            startTimer()
        }
    }

    let store = TaskStore.shared
    let reminders = RemindersSync()

    private var timer: Timer?
    private var debounce: Task<Void, Never>?
    private var rerunRequested = false
    private var lastFullSync = Date.distantPast
    private var started = false

    private init() {
        remindersEnabled = UserDefaults.standard.bool(forKey: "remindersEnabled")
        let interval = UserDefaults.standard.double(forKey: "syncInterval")
        syncInterval = interval > 0 ? interval : 120
    }

    func start() {
        guard !started else { return }
        started = true

        store.onUserChange = { [weak self] in
            Task { @MainActor in self?.localChangeHappened() }
        }

        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: reminders.eventStore, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.remindersEnabled, !self.isSyncing else { return }
                self.scheduleSync(delay: 2)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync(delay: 5, full: true) }
        }

        // Widget hat etwas geändert (z. B. Aufgabe abgehakt)
        DarwinNotificationObserver.shared.observe(AppGroup.storeChangedNotification) { [weak self] in
            Task { @MainActor in
                NotificationCenter.default.post(name: .taskStoreDidChange, object: nil)
                self?.scheduleSync(delay: 0.5)
            }
        }

        startTimer()
        scheduleSync(delay: 0, full: true)
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: syncInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleSync(delay: 0) }
        }
        timer?.tolerance = 15
    }

    private func localChangeHappened() {
        refreshDerivedState()
        scheduleSync(delay: 1.5)
    }

    /// Entprellt: mehrere Änderungen kurz hintereinander lösen nur einen Sync aus.
    func scheduleSync(delay: TimeInterval, full: Bool = false) {
        if full { lastFullSync = .distantPast }
        debounce?.cancel()
        debounce = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        if isSyncing { rerunRequested = true; return }
        isSyncing = true
        defer {
            isSyncing = false
            if rerunRequested {
                rerunRequested = false
                scheduleSync(delay: 1)
            }
        }

        do {
            let full = Date().timeIntervalSince(lastFullSync) > 3600
            let signedIn = GoogleAuth.shared.isSignedIn
            let google = GoogleSync(api: GoogleTasksAPI(tokenProvider: { force in
                try await GoogleAuth.shared.validAccessToken(forceRefresh: force)
            }), store: store)

            if signedIn {
                try await google.run(full: full)
                if full { lastFullSync = Date() }
            }
            if remindersEnabled && RemindersSync.isAuthorized {
                try await reminders.sync(store: store)
                // Änderungen aus Erinnerungen gleich weiter zu Google
                if signedIn && google.hasPendingChanges {
                    try await google.run(full: false)
                    try await reminders.sync(store: store)
                }
            }
            lastSync = Date()
            lastError = nil
        } catch is CancellationError {
        } catch AuthError.notSignedIn {
            lastError = "Bitte erneut bei Google anmelden."
        } catch let error as URLError where error.code == .notConnectedToInternet {
            lastError = "Offline – Änderungen werden später übertragen."
        } catch {
            lastError = error.localizedDescription
            NSLog("GTasks Sync-Fehler: \(error)")
        }

        NotificationCenter.default.post(name: .taskStoreDidChange, object: nil)
        refreshDerivedState()
    }

    /// Mitteilungen, Widgets und Dock-Badge aktualisieren.
    func refreshDerivedState() {
        Task { await NotificationScheduler.shared.reschedule(store: store) }
        WidgetCenter.shared.reloadAllTimelines()
        let overdue = store.allTasks().filter { $0.isOverdue || (!$0.isCompleted && $0.dueDate == .today) }.count
        let showBadge = UserDefaults.standard.object(forKey: "showDockBadge") as? Bool ?? true
        NSApp.dockTile.badgeLabel = showBadge && overdue > 0 ? "\(overdue)" : nil
    }
}

/// Beobachtet systemweite Darwin-Notifications (App ⇄ Widget).
final class DarwinNotificationObserver {
    static let shared = DarwinNotificationObserver()
    private var handlers: [String: () -> Void] = [:]

    func observe(_ name: String, handler: @escaping () -> Void) {
        handlers[name] = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, Unmanaged.passUnretained(self).toOpaque(), { _, observer, name, _, _ in
            guard let observer, let name = name?.rawValue as String? else { return }
            let me = Unmanaged<DarwinNotificationObserver>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { me.handlers[name]?() }
        }, name as CFString, nil, .deliverImmediately)
    }
}
