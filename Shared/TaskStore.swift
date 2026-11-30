import Foundation

/// Markiert eine Löschung, die noch an Google und/oder Erinnerungen weitergegeben werden muss.
struct Tombstone: Identifiable {
    enum Kind: String { case task, list }
    var id: Int
    var kind: Kind
    var googleId: String?
    /// Google-ID der Liste (für DELETE /lists/{list}/tasks/{task})
    var googleListId: String?
    var ekId: String?
}

extension Notification.Name {
    static let taskStoreDidChange = Notification.Name("TaskStoreDidChange")
}

/// Lokale Datenbank – gemeinsame Quelle für App, Widget, Google-Sync und Erinnerungen-Sync.
final class TaskStore: @unchecked Sendable {
    static let shared: TaskStore = {
        do { return try TaskStore(url: AppGroup.databaseURL) }
        catch { fatalError("Datenbank konnte nicht geöffnet werden: \(error)") }
    }()

    let db: SQLiteDatabase
    /// Wird nach jeder Nutzer-Änderung aufgerufen (App: Sync anstoßen, Widget: App benachrichtigen).
    var onUserChange: (() -> Void)?

    init(url: URL) throws {
        db = try SQLiteDatabase(path: url.path)
        try migrate()
    }

    private func migrate() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS lists(
            id TEXT PRIMARY KEY,
            googleId TEXT UNIQUE,
            title TEXT NOT NULL,
            sortIndex INTEGER NOT NULL DEFAULT 0,
            ekCalendarId TEXT,
            ekTitleSnapshot TEXT,
            dirty INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS tasks(
            id TEXT PRIMARY KEY,
            googleId TEXT UNIQUE,
            listId TEXT NOT NULL,
            parentId TEXT,
            title TEXT NOT NULL DEFAULT '',
            notes TEXT NOT NULL DEFAULT '',
            completed INTEGER NOT NULL DEFAULT 0,
            completedAt REAL,
            dueDate TEXT,
            dueMinutes INTEGER,
            position TEXT NOT NULL DEFAULT '',
            sortKey REAL NOT NULL DEFAULT 0,
            webViewLink TEXT,
            googleUpdated TEXT,
            localModified REAL NOT NULL,
            remoteListId TEXT,
            gDirty INTEGER NOT NULL DEFAULT 0,
            gNeedsMove INTEGER NOT NULL DEFAULT 0,
            gBase TEXT,
            ekId TEXT,
            ekSnapshot TEXT,
            ekDirty INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS tasks_list ON tasks(listId);
        CREATE TABLE IF NOT EXISTS tombstones(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL,
            googleId TEXT,
            googleListId TEXT,
            ekId TEXT
        );
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
        """)
    }

    // MARK: - Meta

    func meta(_ key: String) -> String? {
        (try? db.query("SELECT value FROM meta WHERE key=?", [key]))?.first?["value"].string
    }

    func setMeta(_ key: String, _ value: String?) {
        if let value {
            _ = try? db.run("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])
        } else {
            _ = try? db.run("DELETE FROM meta WHERE key=?", [key])
        }
    }

    // MARK: - Lesen

    func lists() -> [TaskList] {
        ((try? db.query("SELECT * FROM lists ORDER BY sortIndex, title COLLATE NOCASE")) ?? []).map(Self.list(from:))
    }

    func list(id: String) -> TaskList? {
        (try? db.query("SELECT * FROM lists WHERE id=?", [id]))?.first.map(Self.list(from:))
    }

    func list(googleId: String) -> TaskList? {
        (try? db.query("SELECT * FROM lists WHERE googleId=?", [googleId]))?.first.map(Self.list(from:))
    }

    func tasks(listId: String) -> [TaskItem] {
        ((try? db.query("SELECT * FROM tasks WHERE listId=? ORDER BY sortKey, id", [listId])) ?? []).map(Self.task(from:))
    }

    func allTasks() -> [TaskItem] {
        ((try? db.query("SELECT * FROM tasks ORDER BY sortKey, id")) ?? []).map(Self.task(from:))
    }

    func task(id: String) -> TaskItem? {
        (try? db.query("SELECT * FROM tasks WHERE id=?", [id]))?.first.map(Self.task(from:))
    }

    func task(googleId: String) -> TaskItem? {
        (try? db.query("SELECT * FROM tasks WHERE googleId=?", [googleId]))?.first.map(Self.task(from:))
    }

    func tombstones() -> [Tombstone] {
        ((try? db.query("SELECT * FROM tombstones ORDER BY id")) ?? []).compactMap { r in
            guard let kind = Tombstone.Kind(rawValue: r["kind"].string ?? "") else { return nil }
            return Tombstone(id: r["id"].int ?? 0, kind: kind, googleId: r["googleId"].string,
                             googleListId: r["googleListId"].string, ekId: r["ekId"].string)
        }
    }

    // MARK: - Nutzer-Aktionen (markieren Änderungen für beide Sync-Richtungen)

    @discardableResult
    func createList(title: String) -> TaskList {
        let maxIndex = (try? db.query("SELECT MAX(sortIndex) AS m FROM lists"))?.first?["m"].int ?? 0
        let list = TaskList(title: title, sortIndex: maxIndex + 1, dirty: true)
        saveList(list)
        userChanged()
        return list
    }

    func renameList(id: String, title: String) {
        guard var list = list(id: id), list.title != title else { return }
        list.title = title
        list.dirty = true
        saveList(list)
        userChanged()
    }

    func deleteList(id: String) {
        guard let list = list(id: id) else { return }
        try? db.transaction {
            for task in tasks(listId: id) {
                try db.run("DELETE FROM tasks WHERE id=?", [task.id])
            }
            try db.run("DELETE FROM lists WHERE id=?", [id])
            if list.googleId != nil || list.ekCalendarId != nil {
                try addTombstone(kind: .list, googleId: list.googleId, googleListId: nil, ekId: list.ekCalendarId)
            }
        }
        userChanged()
    }

    @discardableResult
    func createTask(listId: String, title: String, parentId: String? = nil, dueDate: DayDate? = nil,
                    dueMinutes: Int? = nil, notes: String = "") -> TaskItem {
        let siblings = tasks(listId: listId).filter { $0.parentId == parentId }
        let minKey = siblings.map(\.sortKey).min() ?? 0
        var task = TaskItem(listId: listId, parentId: parentId, title: title, notes: notes,
                            dueDate: dueDate, dueMinutes: dueMinutes, sortKey: minKey - 1)
        task.gDirty = true
        task.ekDirty = true
        save(task)
        userChanged()
        return task
    }

    /// Ändert eine Aufgabe und markiert sie für Google und Erinnerungen.
    func updateTask(id: String, _ mutate: (inout TaskItem) -> Void) {
        guard var task = task(id: id) else { return }
        let before = task
        mutate(&task)
        guard task != before else { return }
        if task.syncFields != before.syncFields { task.gDirty = true }
        if task.reminderFields != before.reminderFields { task.ekDirty = true }
        if task.listId != before.listId || task.parentId != before.parentId || task.sortKey != before.sortKey {
            task.gNeedsMove = true
        }
        if task.listId != before.listId {
            task.ekDirty = true
            // Unteraufgaben wandern mit
            for var child in tasks(listId: before.listId) where child.parentId == task.id {
                child.listId = task.listId
                child.gNeedsMove = true
                child.ekDirty = true
                child.localModified = Date()
                save(child)
            }
        }
        task.localModified = Date()
        save(task)
        userChanged()
    }

    func toggleCompleted(id: String) {
        updateTask(id: id) { $0.setCompleted(!$0.isCompleted) }
    }

    func deleteTask(id: String) {
        guard let task = task(id: id) else { return }
        let children = tasks(listId: task.listId).filter { $0.parentId == id }
        try? db.transaction {
            for t in children + [task] {
                try db.run("DELETE FROM tasks WHERE id=?", [t.id])
                if t.googleId != nil || t.ekId != nil {
                    let gList = t.remoteListId.flatMap { self.list(id: $0)?.googleId }
                    try addTombstone(kind: .task, googleId: t.googleId, googleListId: gList, ekId: t.ekId)
                }
            }
        }
        userChanged()
    }

    /// Verschiebt eine Aufgabe in der Anzeige-Reihenfolge hinter `afterId` (nil = an den Anfang).
    func moveTask(id: String, toParent parentId: String?, after afterId: String?) {
        guard let task = task(id: id) else { return }
        let siblings = tasks(listId: task.listId)
            .filter { $0.parentId == parentId && !$0.isCompleted && $0.id != id }
            .sorted { $0.sortKey < $1.sortKey }
        let newKey: Double
        if let afterId, let idx = siblings.firstIndex(where: { $0.id == afterId }) {
            let prev = siblings[idx].sortKey
            newKey = idx + 1 < siblings.count ? (prev + siblings[idx + 1].sortKey) / 2 : prev + 1
        } else {
            newKey = (siblings.first?.sortKey ?? 0) - 1
        }
        updateTask(id: id) {
            $0.parentId = parentId
            $0.sortKey = newKey
        }
    }

    func clearCompleted(listId: String) {
        for task in tasks(listId: listId) where task.isCompleted && task.parentId == nil {
            deleteTask(id: task.id)
        }
    }

    private func userChanged() {
        NotificationCenter.default.post(name: .taskStoreDidChange, object: nil)
        onUserChange?()
    }

    // MARK: - Low-Level (für Sync-Engines, ohne Änderungs-Markierung)

    func saveList(_ l: TaskList) {
        _ = try? db.run("""
        INSERT INTO lists(id,googleId,title,sortIndex,ekCalendarId,ekTitleSnapshot,dirty) VALUES(?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET googleId=excluded.googleId,title=excluded.title,sortIndex=excluded.sortIndex,
        ekCalendarId=excluded.ekCalendarId,ekTitleSnapshot=excluded.ekTitleSnapshot,dirty=excluded.dirty
        """, [l.id, l.googleId, l.title, l.sortIndex, l.ekCalendarId, l.ekTitleSnapshot, l.dirty])
    }

    func save(_ t: TaskItem) {
        let base: String? = t.gBase.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        let params: [SQLConvertible] = [
            t.id, t.googleId, t.listId, t.parentId, t.title, t.notes, t.isCompleted,
            t.completedAt?.timeIntervalSince1970, t.dueDate?.description, t.dueMinutes, t.position, t.sortKey,
            t.webViewLink, t.googleUpdated, t.localModified.timeIntervalSince1970, t.remoteListId,
            t.gDirty, t.gNeedsMove, base, t.ekId, t.ekSnapshot, t.ekDirty,
        ]
        do {
            try db.run("""
            INSERT INTO tasks(id,googleId,listId,parentId,title,notes,completed,completedAt,dueDate,dueMinutes,position,
            sortKey,webViewLink,googleUpdated,localModified,remoteListId,gDirty,gNeedsMove,gBase,ekId,ekSnapshot,ekDirty)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET googleId=excluded.googleId,listId=excluded.listId,parentId=excluded.parentId,
            title=excluded.title,notes=excluded.notes,completed=excluded.completed,completedAt=excluded.completedAt,
            dueDate=excluded.dueDate,dueMinutes=excluded.dueMinutes,position=excluded.position,sortKey=excluded.sortKey,
            webViewLink=excluded.webViewLink,googleUpdated=excluded.googleUpdated,localModified=excluded.localModified,
            remoteListId=excluded.remoteListId,gDirty=excluded.gDirty,gNeedsMove=excluded.gNeedsMove,gBase=excluded.gBase,
            ekId=excluded.ekId,ekSnapshot=excluded.ekSnapshot,ekDirty=excluded.ekDirty
            """, params)
        } catch {
            NSLog("GTasks: Speichern fehlgeschlagen: \(error)")
        }
    }

    /// Entfernt eine Aufgabe lokal (z. B. weil sie remote gelöscht wurde) und legt ggf. einen Tombstone
    /// für die jeweils andere Seite an.
    func removeTask(id: String, tombstoneGoogle: Bool, tombstoneApple: Bool) {
        guard let t = task(id: id) else { return }
        try? db.transaction {
            try db.run("DELETE FROM tasks WHERE id=?", [id])
            // Unteraufgaben werden zu Hauptaufgaben, statt verwaist zu bleiben
            try db.run("UPDATE tasks SET parentId=NULL WHERE parentId=?", [id])
            let gId = tombstoneGoogle ? t.googleId : nil
            let eId = tombstoneApple ? t.ekId : nil
            if gId != nil || eId != nil {
                let gList = t.remoteListId.flatMap { self.list(id: $0)?.googleId }
                try addTombstone(kind: .task, googleId: gId, googleListId: gList, ekId: eId)
            }
        }
    }

    func removeList(id: String, tombstoneApple: Bool) {
        guard let l = list(id: id) else { return }
        try? db.transaction {
            for t in tasks(listId: id) {
                try db.run("DELETE FROM tasks WHERE id=?", [t.id])
            }
            try db.run("DELETE FROM lists WHERE id=?", [id])
            if tombstoneApple, let ek = l.ekCalendarId {
                try addTombstone(kind: .list, googleId: nil, googleListId: nil, ekId: ek)
            }
        }
    }

    private func addTombstone(kind: Tombstone.Kind, googleId: String?, googleListId: String?, ekId: String?) throws {
        try db.run("INSERT INTO tombstones(kind,googleId,googleListId,ekId) VALUES(?,?,?,?)",
                   [kind.rawValue, googleId, googleListId, ekId])
    }

    /// Markiert einen Teil eines Tombstones als erledigt; ist nichts mehr offen, wird er gelöscht.
    func resolveTombstone(id: Int, google: Bool = false, apple: Bool = false) {
        if google { _ = try? db.run("UPDATE tombstones SET googleId=NULL WHERE id=?", [id]) }
        if apple { _ = try? db.run("UPDATE tombstones SET ekId=NULL WHERE id=?", [id]) }
        _ = try? db.run("DELETE FROM tombstones WHERE googleId IS NULL AND ekId IS NULL")
    }

    /// Entfernt alles (beim Abmelden).
    func reset() {
        try? db.execute("DELETE FROM tasks; DELETE FROM lists; DELETE FROM tombstones; DELETE FROM meta;")
        NotificationCenter.default.post(name: .taskStoreDidChange, object: nil)
    }

    // MARK: - Mapping

    private static func list(from r: SQLRow) -> TaskList {
        TaskList(id: r["id"].string ?? "", googleId: r["googleId"].string, title: r["title"].string ?? "",
                 sortIndex: r["sortIndex"].int ?? 0, ekCalendarId: r["ekCalendarId"].string,
                 ekTitleSnapshot: r["ekTitleSnapshot"].string, dirty: r["dirty"].bool)
    }

    private static func task(from r: SQLRow) -> TaskItem {
        let base = r["gBase"].string.flatMap { try? JSONDecoder().decode(SyncFields.self, from: Data($0.utf8)) }
        return TaskItem(
            id: r["id"].string ?? "", googleId: r["googleId"].string, listId: r["listId"].string ?? "",
            parentId: r["parentId"].string, title: r["title"].string ?? "", notes: r["notes"].string ?? "",
            isCompleted: r["completed"].bool, completedAt: r["completedAt"].double.map(Date.init(timeIntervalSince1970:)),
            dueDate: r["dueDate"].string.flatMap(DayDate.init(string:)), dueMinutes: r["dueMinutes"].int,
            position: r["position"].string ?? "", sortKey: r["sortKey"].double ?? 0,
            webViewLink: r["webViewLink"].string, googleUpdated: r["googleUpdated"].string,
            localModified: Date(timeIntervalSince1970: r["localModified"].double ?? 0),
            remoteListId: r["remoteListId"].string, gDirty: r["gDirty"].bool, gNeedsMove: r["gNeedsMove"].bool,
            gBase: base, ekId: r["ekId"].string, ekSnapshot: r["ekSnapshot"].string, ekDirty: r["ekDirty"].bool)
    }
}
