import Foundation
import UserNotifications

/// Lokale Mitteilungen zum Fälligkeitszeitpunkt – wie die Google-Tasks-App, aber nur auf dem Mac.
@MainActor
final class NotificationScheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationScheduler()

    private let center = UNUserNotificationCenter.current()
    private let duePrefix = "due."
    private let snoozePrefix = "snooze."

    /// Wird aufgerufen, wenn der Nutzer auf eine Mitteilung klickt.
    var onOpenTask: ((String) -> Void)?

    enum Settings {
        static var enabled: Bool { UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true }
        static var notifyAllDay: Bool { UserDefaults.standard.object(forKey: "notifyAllDay") as? Bool ?? true }
        /// Uhrzeit für Aufgaben ohne Uhrzeit (Minuten seit Mitternacht), Standard 09:00
        static var allDayMinutes: Int { UserDefaults.standard.object(forKey: "allDayMinutes") as? Int ?? 9 * 60 }
    }

    func setUp() {
        center.delegate = self
        let complete = UNNotificationAction(identifier: "COMPLETE", title: "Erledigt", options: [])
        let snooze = UNNotificationAction(identifier: "SNOOZE", title: "In 1 Stunde erinnern", options: [])
        let snoozeTomorrow = UNNotificationAction(identifier: "SNOOZE_TOMORROW", title: "Morgen erinnern", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "TASK", actions: [complete, snooze, snoozeTomorrow], intentIdentifiers: []),
        ])
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// Plant die nächsten fälligen Aufgaben neu (macOS erlaubt max. 64 ausstehende Mitteilungen pro App).
    func reschedule(store: TaskStore) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(duePrefix) })

        guard Settings.enabled else { return }
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional else { return }

        let lists = Dictionary(uniqueKeysWithValues: store.lists().map { ($0.id, $0.title) })
        let now = Date()
        let upcoming = store.allTasks()
            .filter { !$0.isCompleted && $0.dueDate != nil && ($0.dueMinutes != nil || Settings.notifyAllDay) }
            .compactMap { t -> (TaskItem, Date)? in
                guard let fire = t.dueInstant(defaultMinutes: Settings.allDayMinutes), fire > now else { return nil }
                return (t, fire)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(60)

        for (task, fire) in upcoming {
            let content = content(for: task, listTitle: lists[task.listId])
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: duePrefix + task.id, content: content, trigger: trigger))
        }
    }

    private func content(for task: TaskItem, listTitle: String?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = task.title.isEmpty ? "(Ohne Titel)" : task.title
        var body: [String] = []
        if let m = task.dueMinutes { body.append("Fällig um \(m.timeOfDayString)") } else { body.append("Heute fällig") }
        if let listTitle { body.append(listTitle) }
        content.subtitle = body.joined(separator: " · ")
        if !task.notes.isEmpty { content.body = String(task.notes.prefix(200)) }
        content.sound = .default
        content.categoryIdentifier = "TASK"
        content.threadIdentifier = task.listId
        content.userInfo = ["taskId": task.id]
        return content
    }

    private func snooze(taskId: String, until date: Date) async {
        guard let task = TaskStore.shared.task(id: taskId) else { return }
        let content = content(for: task, listTitle: TaskStore.shared.list(id: task.listId)?.title)
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: snoozePrefix + taskId, content: content, trigger: trigger))
    }

    // MARK: - Delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let taskId = response.notification.request.content.userInfo["taskId"] as? String else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            let store = TaskStore.shared
            switch action {
            case "COMPLETE":
                store.updateTask(id: taskId) { $0.setCompleted(true) }
            case "SNOOZE":
                Task { await self.snooze(taskId: taskId, until: Date().addingTimeInterval(3600)) }
            case "SNOOZE_TOMORROW":
                let tomorrow = DayDate.today.adding(days: 1).date(minutes: Settings.allDayMinutes)
                Task { await self.snooze(taskId: taskId, until: tomorrow) }
            default:
                self.onOpenTask?(taskId)
            }
        }
    }
}
