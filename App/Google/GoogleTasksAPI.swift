import Foundation

struct GTaskList: Codable {
    var id: String
    var title: String?
    var updated: String?
}

struct GTask: Codable {
    var id: String
    var title: String?
    var notes: String?
    var status: String?
    var due: String?
    var completed: String?
    var deleted: Bool?
    var hidden: Bool?
    var parent: String?
    var position: String?
    var updated: String?
    var webViewLink: String?

    var isCompleted: Bool { status == "completed" }

    var syncFields: SyncFields {
        SyncFields(title: title ?? "", notes: notes ?? "", completed: isCompleted,
                   dueDate: due.flatMap(DayDate.init(string:))?.description)
    }
}

private struct Page<T: Codable>: Codable {
    var items: [T]?
    var nextPageToken: String?
}

enum GoogleAPIError: LocalizedError {
    case notFound
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notFound: return "Nicht gefunden (404)"
        case .http(let code, let msg): return "Google API Fehler \(code): \(msg)"
        }
    }
}

/// Schlanker Client für die Google Tasks REST API v1.
/// Doku: https://developers.google.com/workspace/tasks/reference/rest
struct GoogleTasksAPI {
    let tokenProvider: (_ forceRefresh: Bool) async throws -> String
    private let base = "https://tasks.googleapis.com/tasks/v1"

    // MARK: Listen

    func taskLists() async throws -> [GTaskList] {
        try await paged(path: "/users/@me/lists", query: ["maxResults": "100"])
    }

    func insertTaskList(title: String) async throws -> GTaskList {
        try await request("POST", "/users/@me/lists", body: ["title": title])
    }

    func patchTaskList(id: String, title: String) async throws -> GTaskList {
        try await request("PATCH", "/users/@me/lists/\(id)", body: ["title": title])
    }

    func deleteTaskList(id: String) async throws {
        let _: Empty = try await request("DELETE", "/users/@me/lists/\(id)")
    }

    // MARK: Aufgaben

    /// Alle Aufgaben einer Liste. `showHidden` ist nötig, damit in Googles eigenen Apps erledigte Aufgaben erscheinen.
    func tasks(listId: String, updatedMin: String? = nil, showDeleted: Bool = false) async throws -> [GTask] {
        var q = ["maxResults": "100", "showCompleted": "true", "showHidden": "true",
                 "showDeleted": showDeleted ? "true" : "false"]
        if let updatedMin { q["updatedMin"] = updatedMin }
        return try await paged(path: "/lists/\(listId)/tasks", query: q)
    }

    func insertTask(listId: String, fields: [String: Any], parent: String?, previous: String?) async throws -> GTask {
        var q: [String: String] = [:]
        if let parent { q["parent"] = parent }
        if let previous { q["previous"] = previous }
        return try await request("POST", "/lists/\(listId)/tasks", query: q, body: fields)
    }

    func patchTask(listId: String, taskId: String, fields: [String: Any]) async throws -> GTask {
        try await request("PATCH", "/lists/\(listId)/tasks/\(taskId)", body: fields)
    }

    func deleteTask(listId: String, taskId: String) async throws {
        let _: Empty = try await request("DELETE", "/lists/\(listId)/tasks/\(taskId)")
    }

    func moveTask(listId: String, taskId: String, parent: String?, previous: String?,
                  destinationList: String?) async throws -> GTask {
        var q: [String: String] = [:]
        if let parent { q["parent"] = parent }
        if let previous { q["previous"] = previous }
        if let destinationList { q["destinationTasklist"] = destinationList }
        return try await request("POST", "/lists/\(listId)/tasks/\(taskId)/move", query: q)
    }

    /// JSON-Body für insert/patch. Explizites `null` löscht ein Feld (Patch-Semantik).
    static func body(for f: SyncFields) -> [String: Any] {
        var b: [String: Any] = [
            "title": f.title,
            "notes": f.notes,
            "status": f.completed ? "completed" : "needsAction",
        ]
        b["due"] = f.dueDate.flatMap(DayDate.init(string:))?.googleRFC3339 ?? NSNull()
        if !f.completed { b["completed"] = NSNull() }
        return b
    }

    // MARK: HTTP

    private struct Empty: Codable {}

    private func paged<T: Codable>(path: String, query: [String: String]) async throws -> [T] {
        var all: [T] = []
        var token: String?
        repeat {
            var q = query
            if let token { q["pageToken"] = token }
            let page: Page<T> = try await request("GET", path, query: q)
            all += page.items ?? []
            token = page.nextPageToken
        } while token != nil
        return all
    }

    private func request<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:],
                                       body: [String: Any]? = nil) async throws -> T {
        var comps = URLComponents(string: base + path)!
        if !query.isEmpty { comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }

        var attempt = 0
        var forceRefresh = false
        while true {
            attempt += 1
            var req = URLRequest(url: comps.url!)
            req.httpMethod = method
            req.timeoutInterval = 30
            req.setValue("Bearer \(try await tokenProvider(forceRefresh))", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0

            let rateLimited = status == 403 && String(decoding: data, as: UTF8.self).contains("ateLimitExceeded")
            let retryable = [429, 500, 502, 503, 504].contains(status) || rateLimited
            if retryable && attempt <= 3 {
                try await Task.sleep(for: .seconds(Double(1 << attempt)))
                continue
            }

            switch status {
            case 200..<300:
                if data.isEmpty || T.self == Empty.self { return try JSONDecoder().decode(T.self, from: Data("{}".utf8)) }
                return try JSONDecoder().decode(T.self, from: data)
            case 401 where attempt == 1:
                forceRefresh = true
                continue
            case 404, 410:
                throw GoogleAPIError.notFound
            default:
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                    .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                    ?? String(decoding: data, as: UTF8.self)
                throw GoogleAPIError.http(status, msg)
            }
        }
    }
}
