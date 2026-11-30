import AppIntents
import WidgetKit

struct ListEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Liste"
    static var defaultQuery = ListQuery()

    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct ListQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ListEntity] {
        TaskStore.shared.lists().filter { identifiers.contains($0.id) }.map { ListEntity(id: $0.id, title: $0.title) }
    }

    func suggestedEntities() async throws -> [ListEntity] {
        TaskStore.shared.lists().map { ListEntity(id: $0.id, title: $0.title) }
    }

    func defaultResult() async -> ListEntity? {
        TaskStore.shared.lists().first.map { ListEntity(id: $0.id, title: $0.title) }
    }
}

enum WidgetMode: String, AppEnum {
    case list, today

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Anzeige"
    static var caseDisplayRepresentations: [WidgetMode: DisplayRepresentation] = [
        .list: "Eine Liste",
        .today: "Heute & überfällig (alle Listen)",
    ]
}

enum WidgetSort: String, AppEnum {
    case app, myOrder, date

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Sortierung"
    static var caseDisplayRepresentations: [WidgetSort: DisplayRepresentation] = [
        .app: "Wie in der App",
        .myOrder: "Meine Reihenfolge",
        .date: "Fälligkeitsdatum",
    ]
}

struct SelectListIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Aufgaben anzeigen"
    static var description = IntentDescription("Wähle, welche Aufgaben das Widget zeigt.")

    @Parameter(title: "Anzeige", default: .list)
    var mode: WidgetMode

    @Parameter(title: "Liste")
    var list: ListEntity?

    @Parameter(title: "Sortierung", default: .app)
    var sort: WidgetSort

    @Parameter(title: "Unteraufgaben zeigen", default: true)
    var showSubtasks: Bool

    static var parameterSummary: some ParameterSummary {
        When(\.$mode, .equalTo, .list) {
            Summary { \.$mode; \.$list; \.$sort; \.$showSubtasks }
        } otherwise: {
            Summary { \.$mode }
        }
    }
}

/// Hakt eine Aufgabe direkt im Widget ab. Die Änderung landet in der gemeinsamen Datenbank;
/// die App wird per Darwin-Notification informiert und synchronisiert sie zu Google und Erinnerungen.
struct ToggleTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Aufgabe abhaken"
    static var isDiscoverable = false

    @Parameter(title: "Aufgabe")
    var taskId: String

    init() {}
    init(taskId: String) { self.taskId = taskId }

    func perform() async throws -> some IntentResult {
        TaskStore.shared.toggleCompleted(id: taskId)
        AppGroup.postStoreChanged()
        return .result()
    }
}
