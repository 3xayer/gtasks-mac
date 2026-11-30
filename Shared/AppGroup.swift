import Foundation

enum AppGroup {
    /// Wird über die Build-Einstellung APP_GROUP_ID in die Info.plist geschrieben.
    static var identifier: String {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String) ?? "gtasks.shared"
    }

    /// Gemeinsamer Container von App und Widget. Fällt (z. B. in Tests) auf Application Support zurück.
    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GTasks", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static var databaseURL: URL { containerURL.appendingPathComponent("tasks.sqlite") }

    /// Darwin-Notification, mit der Widget und App sich gegenseitig über Änderungen informieren.
    static var storeChangedNotification: String { identifier + ".storeChanged" }

    static func postStoreChanged() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(storeChangedNotification as CFString), nil, nil, true)
    }

    static let widgetKind = "GTasksListWidget"
}

/// Deep Links: gtasks://task/<id>, gtasks://list/<id>
enum DeepLink {
    static func task(_ id: String) -> URL { URL(string: "gtasks://task/\(id)")! }
    static func list(_ id: String) -> URL { URL(string: "gtasks://list/\(id)")! }

    enum Target: Equatable { case task(String), list(String) }

    static func parse(_ url: URL) -> Target? {
        guard url.scheme == "gtasks", let host = url.host else { return nil }
        let id = url.pathComponents.dropFirst().first ?? ""
        guard !id.isEmpty else { return nil }
        switch host {
        case "task": return .task(id)
        case "list": return .list(id)
        default: return nil
        }
    }
}
