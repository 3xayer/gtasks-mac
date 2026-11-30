import Foundation

struct TaskList: Identifiable, Hashable {
    var id: String
    var googleId: String?
    var title: String
    var sortIndex: Int
    /// Zugeordnete Apple-Erinnerungsliste (EKCalendar.calendarIdentifier)
    var ekCalendarId: String?
    /// Titel der Apple-Liste beim letzten Abgleich (erkennt Umbenennungen in Erinnerungen)
    var ekTitleSnapshot: String?
    /// Titel muss zu Google gepusht werden
    var dirty: Bool

    init(id: String = UUID().uuidString, googleId: String? = nil, title: String, sortIndex: Int = 0,
         ekCalendarId: String? = nil, ekTitleSnapshot: String? = nil, dirty: Bool = false) {
        self.id = id; self.googleId = googleId; self.title = title; self.sortIndex = sortIndex
        self.ekCalendarId = ekCalendarId; self.ekTitleSnapshot = ekTitleSnapshot; self.dirty = dirty
    }
}

/// Die Felder, die zwischen lokal und Google per 3-Wege-Merge abgeglichen werden.
struct SyncFields: Codable, Hashable {
    var title: String
    var notes: String
    var completed: Bool
    var dueDate: String?
}

/// Die Felder, die mit Apple Erinnerungen abgeglichen werden (inkl. lokaler Uhrzeit).
struct ReminderFields: Codable, Equatable {
    var title: String
    var notes: String
    var completed: Bool
    var dueDate: String?
    var dueMinutes: Int?

    var snapshot: String {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        return String(data: (try? enc.encode(self)) ?? Data(), encoding: .utf8) ?? ""
    }
}

struct TaskItem: Identifiable, Hashable {
    var id: String
    var googleId: String?
    var listId: String
    var parentId: String?
    var title: String
    var notes: String
    var isCompleted: Bool
    var completedAt: Date?
    var dueDate: DayDate?
    /// Uhrzeit (Minuten seit Mitternacht). Nur lokal + Apple – die Google API kann keine Uhrzeit speichern.
    var dueMinutes: Int?
    /// Googles Sortierschlüssel (lexikografisch unter Geschwistern)
    var position: String
    /// Lokale Anzeige-Reihenfolge
    var sortKey: Double
    var webViewLink: String?
    var googleUpdated: String?
    var localModified: Date

    // Google-Sync-Zustand
    /// Lokale Listen-ID, in der Google die Aufgabe aktuell führt (für Verschieben zwischen Listen)
    var remoteListId: String?
    var gDirty: Bool
    var gNeedsMove: Bool
    var gBase: SyncFields?

    // Erinnerungen-Sync-Zustand
    var ekId: String?
    var ekSnapshot: String?
    var ekDirty: Bool

    init(id: String = UUID().uuidString, googleId: String? = nil, listId: String, parentId: String? = nil,
         title: String, notes: String = "", isCompleted: Bool = false, completedAt: Date? = nil,
         dueDate: DayDate? = nil, dueMinutes: Int? = nil, position: String = "", sortKey: Double = 0,
         webViewLink: String? = nil, googleUpdated: String? = nil, localModified: Date = Date(),
         remoteListId: String? = nil, gDirty: Bool = false, gNeedsMove: Bool = false, gBase: SyncFields? = nil,
         ekId: String? = nil, ekSnapshot: String? = nil, ekDirty: Bool = true) {
        self.id = id; self.googleId = googleId; self.listId = listId; self.parentId = parentId
        self.title = title; self.notes = notes; self.isCompleted = isCompleted; self.completedAt = completedAt
        self.dueDate = dueDate; self.dueMinutes = dueMinutes; self.position = position; self.sortKey = sortKey
        self.webViewLink = webViewLink; self.googleUpdated = googleUpdated; self.localModified = localModified
        self.remoteListId = remoteListId; self.gDirty = gDirty; self.gNeedsMove = gNeedsMove; self.gBase = gBase
        self.ekId = ekId; self.ekSnapshot = ekSnapshot; self.ekDirty = ekDirty
    }

    var syncFields: SyncFields {
        get { SyncFields(title: title, notes: notes, completed: isCompleted, dueDate: dueDate?.description) }
        set {
            title = newValue.title
            notes = newValue.notes
            setCompleted(newValue.completed)
            let newDue = newValue.dueDate.flatMap(DayDate.init(string:))
            if newDue == nil { dueMinutes = nil }
            dueDate = newDue
        }
    }

    var reminderFields: ReminderFields {
        ReminderFields(title: title, notes: notes, completed: isCompleted,
                       dueDate: dueDate?.description, dueMinutes: dueDate == nil ? nil : dueMinutes)
    }

    mutating func setCompleted(_ done: Bool, at date: Date = Date()) {
        guard done != isCompleted else { return }
        isCompleted = done
        completedAt = done ? date : nil
    }

    /// Zeitpunkt, zu dem die Aufgabe fällig ist (Datum + lokale Uhrzeit oder Standard-Uhrzeit).
    func dueInstant(defaultMinutes: Int) -> Date? {
        dueDate?.date(minutes: dueMinutes ?? defaultMinutes)
    }

    var isOverdue: Bool {
        guard !isCompleted, let dueDate else { return false }
        if dueDate < .today { return true }
        if dueDate == .today, let dueMinutes { return dueDate.date(minutes: dueMinutes) < Date() }
        return false
    }
}

enum Merge {
    /// Feldweiser 3-Wege-Merge: lokal geänderte Felder (≠ Basis) gewinnen, sonst gilt der Google-Stand.
    static func threeWay(local: SyncFields, base: SyncFields?, remote: SyncFields) -> SyncFields {
        guard let base else { return local }
        var merged = remote
        if local.title != base.title { merged.title = local.title }
        if local.notes != base.notes { merged.notes = local.notes }
        if local.completed != base.completed { merged.completed = local.completed }
        if local.dueDate != base.dueDate { merged.dueDate = local.dueDate }
        return merged
    }

    /// Wer gewinnt, wenn eine Aufgabe sowohl lokal als auch in Erinnerungen geändert wurde?
    enum Side { case local, apple }
    static func reminderConflictWinner(localModified: Date, appleModified: Date?) -> Side {
        guard let appleModified else { return .local }
        return appleModified > localModified ? .apple : .local
    }
}
