import EventKit
import Foundation

/// Zwei-Wege-Abgleich lokale Datenbank ⇄ Apple Erinnerungen (EventKit).
///
/// - Jede Google-Liste bekommt eine eigene Erinnerungsliste (gleicher Name). Andere Erinnerungslisten bleiben unberührt.
/// - Änderungen auf Apple-Seite werden über einen Snapshot der zuletzt abgeglichenen Werte erkannt
///   (EventKit liefert keine Änderungshistorie für Erinnerungen).
/// - Jede synchronisierte Erinnerung trägt eine URL `gtasks://task/<id>?g=<googleId>`. Darüber werden Erinnerungen
///   wiedergefunden, falls sich ihre EventKit-ID ändert, und ein Klick darauf öffnet die Aufgabe in GTasks.
/// - Unteraufgaben erscheinen in Erinnerungen als normale Einträge (EventKit kennt keine Unteraufgaben).
/// - Es werden keine Alarme gesetzt – Mitteilungen kommen ausschließlich von GTasks auf dem Mac.
final class RemindersSync {
    let eventStore = EKEventStore()

    static var authorizationStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }
    static var isAuthorized: Bool { authorizationStatus == .fullAccess }

    func requestAccess() async -> Bool {
        (try? await eventStore.requestFullAccessToReminders()) ?? false
    }

    /// Gleicht alle Listen ab. Apple-seitige Änderungen werden lokal mit `gDirty` markiert und beim nächsten
    /// Google-Durchlauf hochgeladen.
    func sync(store: TaskStore) async throws {
        guard Self.isAuthorized else { return }
        eventStore.refreshSourcesIfNecessary()

        // Löschungen
        for tomb in store.tombstones() {
            guard let ekId = tomb.ekId else { continue }
            switch tomb.kind {
            case .task:
                if let item = eventStore.calendarItem(withIdentifier: ekId) as? EKReminder {
                    try? eventStore.remove(item, commit: true)
                }
            case .list:
                if let cal = eventStore.calendar(withIdentifier: ekId) {
                    try? eventStore.removeCalendar(cal, commit: true)
                }
            }
            store.resolveTombstone(id: tomb.id, apple: true)
        }

        for list in store.lists() {
            try await syncList(list, store: store)
        }
    }

    // MARK: - Liste

    private func syncList(_ original: TaskList, store: TaskStore) async throws {
        var list = original
        var calendar: EKCalendar
        var freshCalendar = false

        if let id = list.ekCalendarId, let existing = eventStore.calendar(withIdentifier: id) {
            calendar = existing
        } else {
            calendar = try await adoptOrCreateCalendar(title: list.title, store: store)
            list.ekCalendarId = calendar.calendarIdentifier
            list.ekTitleSnapshot = calendar.title
            store.saveList(list)
            freshCalendar = true
        }

        // Umbenennung
        if let snap = list.ekTitleSnapshot, calendar.title != snap {
            list.title = calendar.title          // in Erinnerungen umbenannt → zu Google
            list.dirty = true
            list.ekTitleSnapshot = calendar.title
            store.saveList(list)
        } else if calendar.title != list.title {
            calendar.title = list.title
            try eventStore.saveCalendar(calendar, commit: true)
            list.ekTitleSnapshot = list.title
            store.saveList(list)
        } else if list.ekTitleSnapshot == nil {
            list.ekTitleSnapshot = calendar.title
            store.saveList(list)
        }

        let reminders = await fetchReminders(in: calendar)
        var byId: [String: EKReminder] = [:]
        for r in reminders { byId[r.calendarItemIdentifier] = r }
        var claimed = Set<String>()

        var tasks = store.tasks(listId: list.id)
        if freshCalendar {
            // Neue/übernommene Apple-Liste: alte Zuordnungen sind ungültig
            for i in tasks.indices where tasks[i].ekId != nil {
                tasks[i].ekId = nil
                tasks[i].ekSnapshot = nil
                tasks[i].ekDirty = true
                store.save(tasks[i])
            }
        }

        // Zuordnung über URL (falls sich die EventKit-ID geändert hat)
        var byLocalId: [String: EKReminder] = [:]
        var byGoogleId: [String: EKReminder] = [:]
        for r in reminders {
            guard let link = Self.link(of: r) else { continue }
            byLocalId[link.localId] = r
            if let g = link.googleId { byGoogleId[g] = r }
        }

        func match(_ t: TaskItem) -> EKReminder? {
            if let ekId = t.ekId, let r = byId[ekId] { return r }
            if let r = byLocalId[t.id] { return r }
            if let g = t.googleId, let r = byGoogleId[g] { return r }
            return nil
        }

        let mapped = tasks.filter { $0.ekId != nil }
        let missing = mapped.filter { match($0) == nil }
        // Sicherheitsnetz: verschwinden auf einen Schlag ALLE zugeordneten Erinnerungen, ist eher die Apple-Seite
        // zurückgesetzt worden als dass der Nutzer alles gelöscht hat → neu anlegen statt in Google zu löschen.
        let suspiciousMassDeletion = missing.count >= 5 && missing.count == mapped.count

        let syncedCalendars = Set(store.lists().compactMap(\.ekCalendarId))

        for snapshot in tasks {
            // frisch lesen, damit parallele Nutzer-Änderungen nicht überschrieben werden
            guard var t = store.task(id: snapshot.id), t.listId == list.id else { continue }
            if let r = match(t) {
                claimed.insert(r.calendarItemIdentifier)
                try reconcile(task: &t, reminder: r, store: store)
            } else if let ekId = t.ekId, let elsewhere = eventStore.calendarItem(withIdentifier: ekId) as? EKReminder {
                if syncedCalendars.contains(elsewhere.calendar.calendarIdentifier) {
                    continue // in eine andere synchronisierte Liste verschoben – der Durchlauf dort übernimmt sie
                }
                // In eine nicht synchronisierte Apple-Liste verschoben → gehört nicht mehr zu Google
                store.removeTask(id: t.id, tombstoneGoogle: true, tombstoneApple: false)
            } else if t.ekId != nil && !suspiciousMassDeletion {
                // In Erinnerungen gelöscht → auch lokal und bei Google löschen
                store.removeTask(id: t.id, tombstoneGoogle: true, tombstoneApple: false)
            } else {
                try createReminder(for: &t, in: calendar, store: store)
            }
        }

        // Erinnerungen ohne zugehörige Aufgabe in dieser Liste
        for r in reminders where !claimed.contains(r.calendarItemIdentifier) {
            if let link = Self.link(of: r) {
                let existing = store.task(id: link.localId) ?? link.googleId.flatMap { store.task(googleId: $0) }
                if var t = existing {
                    // In Erinnerungen in eine andere Liste verschoben
                    t.listId = list.id
                    t.parentId = nil
                    t.gNeedsMove = true
                    t.ekId = r.calendarItemIdentifier
                    t.ekDirty = false
                    applyApple(r, to: &t)
                    t.ekSnapshot = Self.fields(of: r).snapshot
                    store.save(t)
                } else {
                    // Verwaiste Erinnerung einer gelöschten Aufgabe
                    try? eventStore.remove(r, commit: true)
                }
            } else {
                // Neu in Erinnerungen angelegt → neue Aufgabe (wird zu Google gepusht)
                var t = TaskItem(listId: list.id, title: r.title ?? "")
                t.sortKey = (tasks.map(\.sortKey).min() ?? 0) - 1
                applyApple(r, to: &t)
                t.gDirty = true
                t.ekId = r.calendarItemIdentifier
                r.url = Self.url(for: t)
                try eventStore.save(r, commit: true)
                t.ekSnapshot = Self.fields(of: r).snapshot
                t.ekDirty = false
                store.save(t)
            }
        }
    }

    private func adoptOrCreateCalendar(title: String, store: TaskStore) async throws -> EKCalendar {
        let used = Set(store.lists().compactMap(\.ekCalendarId))
        // Eine gleichnamige Liste nur übernehmen, wenn sie nachweislich von GTasks stammt (z. B. nach Neuinstallation).
        // Eine private Erinnerungsliste mit zufällig gleichem Namen wird nie angefasst.
        let candidates = eventStore.calendars(for: .reminder)
            .filter { $0.title == title && !used.contains($0.calendarIdentifier) && $0.allowsContentModifications }
        for candidate in candidates {
            let items = await fetchReminders(in: candidate)
            if !items.isEmpty && items.allSatisfy({ Self.link(of: $0) != nil }) {
                return candidate
            }
        }
        let cal = EKCalendar(for: .reminder, eventStore: eventStore)
        cal.title = title
        cal.source = eventStore.defaultCalendarForNewReminders()?.source
            ?? eventStore.sources.first(where: { $0.sourceType == .calDAV })
            ?? eventStore.sources.first(where: { $0.sourceType == .local })
        try eventStore.saveCalendar(cal, commit: true)
        return cal
    }

    // MARK: - Aufgabe

    private func reconcile(task t: inout TaskItem, reminder r: EKReminder, store: TaskStore) throws {
        let appleFields = Self.fields(of: r)
        let appleChanged = appleFields.snapshot != t.ekSnapshot
        let wantsURL = Self.url(for: t)

        if appleChanged && (!t.ekDirty || Merge.reminderConflictWinner(localModified: t.localModified,
                                                                       appleModified: r.lastModifiedDate) == .apple) {
            applyApple(r, to: &t)
            t.ekId = r.calendarItemIdentifier
            t.ekSnapshot = appleFields.snapshot
            t.ekDirty = false
            store.save(t)
            if r.url != wantsURL { r.url = wantsURL; try eventStore.save(r, commit: true) }
        } else if t.ekDirty || r.url != wantsURL {
            // Bewusst nicht „Felder ungleich“ prüfen: EventKit normalisiert manche Werte, das würde endlos schreiben.
            write(t, to: r)
            try eventStore.save(r, commit: true)
            t.ekId = r.calendarItemIdentifier
            t.ekSnapshot = Self.fields(of: r).snapshot
            t.ekDirty = false
            store.save(t)
        } else if t.ekId != r.calendarItemIdentifier {
            t.ekId = r.calendarItemIdentifier
            store.save(t)
        }
    }

    private func createReminder(for t: inout TaskItem, in calendar: EKCalendar, store: TaskStore) throws {
        let r = EKReminder(eventStore: eventStore)
        r.calendar = calendar
        write(t, to: r)
        try eventStore.save(r, commit: true)
        t.ekId = r.calendarItemIdentifier
        t.ekSnapshot = Self.fields(of: r).snapshot
        t.ekDirty = false
        store.save(t)
    }

    /// Apple-Änderung in die lokale Aufgabe übernehmen; markiert sie für Google, falls nötig.
    private func applyApple(_ r: EKReminder, to t: inout TaskItem) {
        let before = t.syncFields
        let f = Self.fields(of: r)
        t.title = f.title
        t.notes = f.notes
        t.setCompleted(f.completed, at: r.completionDate ?? Date())
        if f.completed, let done = r.completionDate { t.completedAt = done }
        t.dueDate = f.dueDate.flatMap(DayDate.init(string:))
        t.dueMinutes = f.dueMinutes
        if t.syncFields != before { t.gDirty = true }
        t.localModified = r.lastModifiedDate ?? Date()
    }

    private func write(_ t: TaskItem, to r: EKReminder) {
        r.title = t.title
        r.notes = t.notes.isEmpty ? nil : t.notes
        r.isCompleted = t.isCompleted
        if t.isCompleted, let done = t.completedAt { r.completionDate = done }
        if let due = t.dueDate {
            var c = DateComponents()
            c.calendar = Calendar.current
            c.year = due.year; c.month = due.month; c.day = due.day
            if let m = t.dueMinutes {
                c.hour = m / 60; c.minute = m % 60
                c.timeZone = TimeZone.current
            }
            r.dueDateComponents = c
        } else {
            r.dueDateComponents = nil
        }
        r.url = Self.url(for: t)
    }

    static func fields(of r: EKReminder) -> ReminderFields {
        let c = r.dueDateComponents
        let day = c.flatMap(DayDate.init(components:))
        var minutes: Int?
        if day != nil, let h = c?.hour { minutes = h * 60 + (c?.minute ?? 0) }
        return ReminderFields(title: r.title ?? "", notes: r.notes ?? "", completed: r.isCompleted,
                              dueDate: day?.description, dueMinutes: minutes)
    }

    static func url(for t: TaskItem) -> URL {
        var comps = URLComponents(url: DeepLink.task(t.id), resolvingAgainstBaseURL: false)!
        if let g = t.googleId { comps.queryItems = [URLQueryItem(name: "g", value: g)] }
        return comps.url!
    }

    static func link(of r: EKReminder) -> (localId: String, googleId: String?)? {
        guard let url = r.url, case .task(let id)? = DeepLink.parse(url) else { return nil }
        let g = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "g" })?.value
        return (id, g)
    }

    private func fetchReminders(in calendar: EKCalendar) async -> [EKReminder] {
        await withCheckedContinuation { cont in
            let predicate = eventStore.predicateForReminders(in: [calendar])
            eventStore.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
    }
}
