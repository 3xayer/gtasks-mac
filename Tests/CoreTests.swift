import XCTest

final class MergeTests: XCTestCase {
    let base = SyncFields(title: "A", notes: "n", completed: false, dueDate: "2026-12-01")

    func testRemoteChangeWinsWhenLocalUntouched() {
        var remote = base; remote.title = "B"
        XCTAssertEqual(Merge.threeWay(local: base, base: base, remote: remote), remote)
    }

    func testFieldLevelMerge() {
        var local = base; local.title = "Lokal"
        var remote = base; remote.notes = "Remote-Notiz"; remote.completed = true
        let merged = Merge.threeWay(local: local, base: base, remote: remote)
        XCTAssertEqual(merged.title, "Lokal")
        XCTAssertEqual(merged.notes, "Remote-Notiz")
        XCTAssertTrue(merged.completed)
    }

    func testLocalWinsOnSameFieldConflict() {
        var local = base; local.dueDate = nil
        var remote = base; remote.dueDate = "2026-12-24"
        XCTAssertNil(Merge.threeWay(local: local, base: base, remote: remote).dueDate)
    }

    func testNoBaseMeansLocal() {
        var local = base; local.title = "X"
        XCTAssertEqual(Merge.threeWay(local: local, base: nil, remote: base), local)
    }

    func testReminderConflictWinner() {
        let now = Date()
        XCTAssertEqual(Merge.reminderConflictWinner(localModified: now, appleModified: now.addingTimeInterval(5)), .apple)
        XCTAssertEqual(Merge.reminderConflictWinner(localModified: now, appleModified: now.addingTimeInterval(-5)), .local)
        XCTAssertEqual(Merge.reminderConflictWinner(localModified: now, appleModified: nil), .local)
    }
}

final class DayDateTests: XCTestCase {
    func testParsesGoogleTimestamp() {
        let d = DayDate(string: "2026-12-01T00:00:00.000Z")
        XCTAssertEqual(d, DayDate(year: 2026, month: 12, day: 1))
        XCTAssertEqual(d?.googleRFC3339, "2026-12-01T00:00:00.000Z")
    }

    func testRejectsGarbage() {
        XCTAssertNil(DayDate(string: "kein datum"))
        XCTAssertNil(DayDate(string: "2026-13-01"))
    }

    func testOrderingAndAdding() {
        let d = DayDate(year: 2026, month: 12, day: 31)
        XCTAssertEqual(d.adding(days: 1), DayDate(year: 2027, month: 1, day: 1))
        XCTAssertLessThan(d, d.adding(days: 1))
    }

    func testDeepLinkRoundTrip() {
        XCTAssertEqual(DeepLink.parse(DeepLink.task("abc")), .task("abc"))
        XCTAssertEqual(DeepLink.parse(URL(string: "gtasks://task/abc?g=xyz")!), .task("abc"))
        XCTAssertNil(DeepLink.parse(URL(string: "https://example.com")!))
    }
}

final class TaskStoreTests: XCTestCase {
    var store: TaskStore!
    var url: URL!

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("gtasks-test-\(UUID().uuidString).sqlite")
        store = try TaskStore(url: url)
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: url)
    }

    func testCreateMarksDirtyForBothSides() {
        let list = store.createList(title: "Inbox")
        let t = store.createTask(listId: list.id, title: "Hallo")
        let loaded = store.task(id: t.id)!
        XCTAssertTrue(loaded.gDirty)
        XCTAssertTrue(loaded.ekDirty)
        XCTAssertNil(loaded.googleId)
    }

    func testUpdateTracksOnlyRelevantFlags() {
        let list = store.createList(title: "Inbox")
        var t = store.createTask(listId: list.id, title: "A")
        t.gDirty = false; t.ekDirty = false
        store.save(t)

        // Uhrzeit betrifft nur Apple (Google kennt keine Uhrzeit)
        store.updateTask(id: t.id) { $0.dueDate = .today; $0.dueMinutes = 600 }
        var loaded = store.task(id: t.id)!
        XCTAssertTrue(loaded.gDirty, "Datum muss zu Google")
        XCTAssertTrue(loaded.ekDirty)

        loaded.gDirty = false; loaded.ekDirty = false
        store.save(loaded)
        store.updateTask(id: t.id) { $0.dueMinutes = 720 }
        loaded = store.task(id: t.id)!
        XCTAssertFalse(loaded.gDirty, "Nur Uhrzeit geändert → nichts für Google")
        XCTAssertTrue(loaded.ekDirty)
    }

    func testCompletedPersistsAndRoundTrips() {
        let list = store.createList(title: "Inbox")
        let t = store.createTask(listId: list.id, title: "A", dueDate: DayDate(year: 2026, month: 5, day: 4))
        store.toggleCompleted(id: t.id)
        let loaded = store.task(id: t.id)!
        XCTAssertTrue(loaded.isCompleted)
        XCTAssertNotNil(loaded.completedAt)
        XCTAssertEqual(loaded.dueDate, DayDate(year: 2026, month: 5, day: 4))
    }

    func testDeleteCreatesTombstoneOnlyForSyncedTasks() {
        let list = store.createList(title: "Inbox")
        let local = store.createTask(listId: list.id, title: "nur lokal")
        store.deleteTask(id: local.id)
        XCTAssertTrue(store.tombstones().isEmpty)

        var synced = store.createTask(listId: list.id, title: "synced")
        synced.googleId = "g1"; synced.ekId = "e1"; synced.remoteListId = list.id
        store.save(synced)
        store.deleteTask(id: synced.id)
        let tombs = store.tombstones()
        XCTAssertEqual(tombs.count, 1)
        XCTAssertEqual(tombs.first?.googleId, "g1")
        XCTAssertEqual(tombs.first?.ekId, "e1")

        store.resolveTombstone(id: tombs[0].id, google: true)
        XCTAssertEqual(store.tombstones().count, 1)
        store.resolveTombstone(id: tombs[0].id, apple: true)
        XCTAssertTrue(store.tombstones().isEmpty)
    }

    func testMoveTaskOrdersBetweenNeighbours() {
        let list = store.createList(title: "Inbox")
        let c = store.createTask(listId: list.id, title: "C")
        let b = store.createTask(listId: list.id, title: "B")
        let a = store.createTask(listId: list.id, title: "A")
        // Reihenfolge: A, B, C (neue Aufgaben oben)
        store.moveTask(id: c.id, toParent: nil, after: a.id)
        let order = store.tasks(listId: list.id).sorted { $0.sortKey < $1.sortKey }.map(\.title)
        XCTAssertEqual(order, ["A", "C", "B"])
        XCTAssertTrue(store.task(id: c.id)!.gNeedsMove)
        _ = b
    }

    func testMovingListMovesSubtasks() {
        let l1 = store.createList(title: "Eins")
        let l2 = store.createList(title: "Zwei")
        let parent = store.createTask(listId: l1.id, title: "Eltern")
        let child = store.createTask(listId: l1.id, title: "Kind", parentId: parent.id)
        store.updateTask(id: parent.id) { $0.listId = l2.id }
        XCTAssertEqual(store.task(id: child.id)?.listId, l2.id)
    }

    func testReminderSnapshotIsStable() {
        let f = ReminderFields(title: "A", notes: "", completed: false, dueDate: "2026-01-02", dueMinutes: 90)
        XCTAssertEqual(f.snapshot, f.snapshot)
        XCTAssertNotEqual(f.snapshot, ReminderFields(title: "A", notes: "", completed: true, dueDate: "2026-01-02",
                                                     dueMinutes: 90).snapshot)
    }
}
