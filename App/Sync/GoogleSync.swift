import Foundation

/// Zwei-Wege-Abgleich lokale Datenbank ⇄ Google Tasks.
///
/// Ablauf pro Durchlauf:
/// 1. Listen abgleichen (neu/umbenannt/gelöscht)
/// 2. Ausstehende Löschungen (Tombstones) zu Google schicken
/// 3. Pro Liste: Änderungen holen (`updatedMin`, inkl. gelöschter) und per 3-Wege-Merge einarbeiten
/// 4. Lokale Änderungen pushen (insert → move → patch)
/// 5. Anzeige-Reihenfolge aus Googles `position` neu berechnen
///
/// Google bietet keine Push-Benachrichtigungen – es wird regelmäßig abgefragt.
struct GoogleSync {
    let api: GoogleTasksAPI
    let store: TaskStore

    func run(full: Bool) async throws {
        try await syncLists()
        try await pushTombstones()
        for list in store.lists() {
            guard let gListId = list.googleId else { continue }
            try await pullTasks(list: list, googleListId: gListId, full: full)
            try await pushTasks(list: list, googleListId: gListId)
            recomputeSortKeys(listId: list.id)
        }
    }

    /// Gibt es noch lokale Änderungen, die zu Google müssen?
    var hasPendingChanges: Bool {
        let rows = (try? store.db.query("""
            SELECT (SELECT COUNT(*) FROM tasks WHERE gDirty=1 OR gNeedsMove=1 OR googleId IS NULL)
                 + (SELECT COUNT(*) FROM lists WHERE dirty=1 OR googleId IS NULL)
                 + (SELECT COUNT(*) FROM tombstones WHERE googleId IS NOT NULL) AS n
            """)) ?? []
        return (rows.first?["n"].int ?? 0) > 0
    }

    // MARK: - Listen

    private func syncLists() async throws {
        // Lokal neu angelegte Listen zuerst anlegen
        for var list in store.lists() where list.googleId == nil {
            let created = try await api.insertTaskList(title: list.title)
            list.googleId = created.id
            list.dirty = false
            store.saveList(list)
        }
        // Umbenennungen pushen
        for var list in store.lists() where list.dirty {
            guard let gId = list.googleId else { continue }
            do {
                _ = try await api.patchTaskList(id: gId, title: list.title)
                list.dirty = false
                store.saveList(list)
            } catch GoogleAPIError.notFound {
                // remote gelöscht – wird unten entfernt
            }
        }

        let remote = try await api.taskLists()
        let remoteIds = Set(remote.map(\.id))
        for (index, r) in remote.enumerated() {
            if var local = store.list(googleId: r.id) {
                if !local.dirty, let title = r.title, title != local.title { local.title = title }
                local.sortIndex = index
                store.saveList(local)
            } else {
                store.saveList(TaskList(googleId: r.id, title: r.title ?? "Liste", sortIndex: index))
            }
        }
        for list in store.lists() where list.googleId != nil && !remoteIds.contains(list.googleId!) {
            // In Google gelöscht → lokal und in Erinnerungen entfernen
            store.removeList(id: list.id, tombstoneApple: true)
        }
    }

    private func pushTombstones() async throws {
        for tomb in store.tombstones() {
            guard let gId = tomb.googleId else { continue }
            do {
                switch tomb.kind {
                case .task:
                    if let gList = tomb.googleListId {
                        try await api.deleteTask(listId: gList, taskId: gId)
                    }
                case .list:
                    try await api.deleteTaskList(id: gId)
                }
            } catch GoogleAPIError.notFound {
                // schon weg
            }
            store.resolveTombstone(id: tomb.id, google: true)
        }
    }

    // MARK: - Pull

    private func pullTasks(list: TaskList, googleListId: String, full: Bool) async throws {
        let cursorKey = "gCursor.\(googleListId)"
        let cursor = full ? nil : store.meta(cursorKey)
        let remote = try await api.tasks(listId: googleListId, updatedMin: cursor, showDeleted: !full)
        let now = Date()

        for r in remote {
            if r.deleted == true {
                if let local = store.task(googleId: r.id), !local.gNeedsMove || local.remoteListId == list.id {
                    store.removeTask(id: local.id, tombstoneGoogle: false, tombstoneApple: true)
                }
                continue
            }

            guard var t = store.task(googleId: r.id) else {
                var new = TaskItem(googleId: r.id, listId: list.id, title: r.title ?? "",
                                   position: r.position ?? "", localModified: now)
                new.syncFields = r.syncFields
                new.completedAt = RFC3339.parse(r.completed) ?? (r.isCompleted ? now : nil)
                new.webViewLink = r.webViewLink
                new.googleUpdated = r.updated
                new.remoteListId = list.id
                new.gBase = r.syncFields
                new.ekDirty = true
                store.save(new)
                continue
            }

            let beforeReminder = t.reminderFields
            if t.gDirty {
                let merged = Merge.threeWay(local: t.syncFields, base: t.gBase, remote: r.syncFields)
                t.syncFields = merged
                if merged == r.syncFields { t.gDirty = false }
            } else if t.syncFields != r.syncFields {
                t.syncFields = r.syncFields
            }
            if t.isCompleted, let done = RFC3339.parse(r.completed) { t.completedAt = done }
            t.gBase = r.syncFields
            t.webViewLink = r.webViewLink
            t.googleUpdated = r.updated
            if !t.gNeedsMove {
                t.position = r.position ?? t.position
                if t.listId != list.id { t.listId = list.id; t.ekDirty = true } // remote in andere Liste verschoben
                t.remoteListId = list.id
            }
            if t.reminderFields != beforeReminder {
                t.ekDirty = true
                t.localModified = now
            }
            store.save(t)
        }

        // Eltern-Beziehungen (Unteraufgaben) auflösen – Eltern können später in der Liste kommen
        for r in remote where r.deleted != true {
            guard var t = store.task(googleId: r.id), !t.gNeedsMove else { continue }
            let parentId = r.parent.flatMap { store.task(googleId: $0)?.id }
            if t.parentId != parentId {
                t.parentId = parentId
                store.save(t)
            }
        }

        if full {
            // Was Google nicht mehr kennt, wurde dort gelöscht
            let remoteIds = Set(remote.map(\.id))
            for t in store.tasks(listId: list.id)
            where t.googleId != nil && !remoteIds.contains(t.googleId!) && !t.gNeedsMove && t.remoteListId == list.id {
                store.removeTask(id: t.id, tombstoneGoogle: false, tombstoneApple: true)
            }
        }

        if let newest = remote.compactMap(\.updated).max(), newest > (store.meta(cursorKey) ?? "") {
            store.setMeta(cursorKey, newest)
        }
    }

    // MARK: - Push

    private func pushTasks(list: TaskList, googleListId: String) async throws {
        // Eltern vor Kindern, damit Unteraufgaben ihre Google-Parent-ID kennen
        let ordered = store.tasks(listId: list.id).sorted { ($0.parentId == nil ? 0 : 1) < ($1.parentId == nil ? 0 : 1) }

        for snapshot in ordered {
            guard let t = store.task(id: snapshot.id), t.listId == list.id else { continue }
            let parentG = t.parentId.flatMap { store.task(id: $0)?.googleId }
            if t.parentId != nil && parentG == nil { continue } // Eltern noch nicht bei Google

            do {
                if t.googleId == nil {
                    let sent = t.syncFields
                    let created = try await api.insertTask(listId: googleListId, fields: GoogleTasksAPI.body(for: sent),
                                                           parent: parentG, previous: previousSiblingGoogleId(of: t))
                    update(t.id) { cur in
                        cur.googleId = created.id
                        cur.remoteListId = list.id
                        cur.position = created.position ?? ""
                        cur.webViewLink = created.webViewLink
                        cur.googleUpdated = created.updated
                        cur.gNeedsMove = false
                        self.adopt(remote: created.syncFields, sent: sent, into: &cur)
                    }
                    continue
                }

                if t.gNeedsMove, let gId = t.googleId {
                    let sourceList = t.remoteListId.flatMap { store.list(id: $0)?.googleId } ?? googleListId
                    let previous = t.isCompleted ? nil : previousSiblingGoogleId(of: t)
                    let moved = try await api.moveTask(listId: sourceList, taskId: gId, parent: parentG,
                                                       previous: previous,
                                                       destinationList: sourceList == googleListId ? nil : googleListId)
                    update(t.id) { cur in
                        cur.googleId = moved.id
                        cur.remoteListId = list.id
                        cur.position = moved.position ?? cur.position
                        cur.googleUpdated = moved.updated
                        cur.gNeedsMove = false
                    }
                }

                if let fresh = store.task(id: t.id), fresh.gDirty, let gId = fresh.googleId {
                    let sent = fresh.syncFields
                    let patched = try await api.patchTask(listId: googleListId, taskId: gId,
                                                          fields: GoogleTasksAPI.body(for: sent))
                    update(t.id) { cur in
                        cur.googleUpdated = patched.updated
                        cur.webViewLink = patched.webViewLink
                        self.adopt(remote: patched.syncFields, sent: sent, into: &cur)
                    }
                }
            } catch GoogleAPIError.notFound {
                // Bei Google inzwischen gelöscht
                store.removeTask(id: t.id, tombstoneGoogle: false, tombstoneApple: true)
            } catch let GoogleAPIError.http(code, msg) where (400..<500).contains(code) {
                // Fachlicher Fehler bei genau dieser Aufgabe – nicht den ganzen Sync blockieren
                NSLog("GTasks: Aufgabe \(t.id) konnte nicht synchronisiert werden: \(code) \(msg)")
            }
        }
    }

    /// Übernimmt Googles Antwort, sofern der Nutzer währenddessen nichts geändert hat.
    private func adopt(remote: SyncFields, sent: SyncFields, into cur: inout TaskItem) {
        cur.gBase = remote
        if cur.syncFields == sent {
            let before = cur.reminderFields
            cur.syncFields = remote
            cur.gDirty = false
            if cur.reminderFields != before { cur.ekDirty = true }
        } else {
            cur.gDirty = true
        }
    }

    private func update(_ id: String, _ body: (inout TaskItem) -> Void) {
        guard var cur = store.task(id: id) else { return }
        body(&cur)
        store.save(cur)
    }

    private func previousSiblingGoogleId(of t: TaskItem) -> String? {
        let siblings = store.tasks(listId: t.listId)
            .filter { $0.parentId == t.parentId && !$0.isCompleted }
            .sorted { $0.sortKey < $1.sortKey }
        guard let idx = siblings.firstIndex(where: { $0.id == t.id }), idx > 0 else { return nil }
        return siblings[..<idx].last(where: { $0.googleId != nil })?.googleId
    }

    /// Übernimmt Googles Reihenfolge, sobald keine lokalen Umsortierungen mehr ausstehen.
    private func recomputeSortKeys(listId: String) {
        let tasks = store.tasks(listId: listId)
        guard !tasks.contains(where: { $0.googleId == nil || $0.gNeedsMove }) else { return }
        let sorted = tasks.sorted { $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position }
        try? store.db.transaction {
            for (i, var t) in sorted.enumerated() where t.sortKey != Double(i) {
                t.sortKey = Double(i)
                store.save(t)
            }
        }
    }
}
