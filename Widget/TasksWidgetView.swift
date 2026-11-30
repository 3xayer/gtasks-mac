import AppIntents
import SwiftUI
import WidgetKit

struct WidgetTask: Identifiable, Hashable {
    let id: String
    let title: String
    let dueLabel: String?
    let overdue: Bool
    let isSubtask: Bool
}

struct TasksEntry: TimelineEntry {
    let date: Date
    let title: String
    let listId: String?
    let tasks: [WidgetTask]
    let openCount: Int
    let signedOut: Bool
}

/// Layout-Maße pro Widget-Größe. Die Zeilenhöhen sind bewusst großzügig geschätzt,
/// damit nie etwas abgeschnitten wird – lieber eine Zeile weniger und „+ n weitere“.
private struct Metrics {
    let titleFont: Font
    let dueFont: Font
    let showDue: Bool
    let rowSpacing: CGFloat
    let titleLine: CGFloat
    let dueLine: CGFloat
    let header: CGFloat
    let moreLine: CGFloat

    func height(of task: WidgetTask) -> CGFloat {
        titleLine + (showDue && task.dueLabel != nil ? dueLine : 0)
    }

    static func forFamily(_ family: WidgetFamily) -> Metrics {
        switch family {
        case .systemSmall:
            return Metrics(titleFont: .caption, dueFont: .caption2, showDue: false, rowSpacing: 4,
                           titleLine: 15, dueLine: 0, header: 22, moreLine: 13)
        default:
            return Metrics(titleFont: .callout, dueFont: .caption2, showDue: true, rowSpacing: 5,
                           titleLine: 16, dueLine: 13, header: 22, moreLine: 13)
        }
    }
}

struct TasksWidgetView: View {
    let entry: TasksEntry
    /// Nur für Vorschau-Renderings außerhalb von WidgetKit
    var familyOverride: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        Group {
            if entry.signedOut {
                VStack(spacing: 6) {
                    Image(systemName: "checklist").font(.title)
                    Text("GTasks öffnen und bei Google anmelden").font(.caption).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    content(height: geo.size.height)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
        .containerBackground(.background, for: .widget)
        .widgetURL(entry.listId.map(DeepLink.list) ?? URL(string: "gtasks://open"))
    }

    /// Wie viele Aufgaben passen in die verfügbare Höhe?
    private func visibleCount(in height: CGFloat, m: Metrics) -> Int {
        let available = height - m.header
        func fits(_ n: Int, reserveMore: Bool) -> Bool {
            let rows = entry.tasks.prefix(n).reduce(CGFloat(0)) { $0 + m.height(of: $1) }
            let spacing = CGFloat(max(n - 1, 0)) * m.rowSpacing
            return rows + spacing + (reserveMore ? m.rowSpacing + m.moreLine : 0) <= available
        }
        if fits(entry.tasks.count, reserveMore: false) { return entry.tasks.count }
        var n = 0
        while n < entry.tasks.count && fits(n + 1, reserveMore: true) { n += 1 }
        return n
    }

    @ViewBuilder
    private func content(height: CGFloat) -> some View {
        let m = Metrics.forFamily(family)
        let count = visibleCount(in: height, m: m)

        VStack(alignment: .leading, spacing: m.rowSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                Spacer()
                Text("\(entry.openCount)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(height: m.header - m.rowSpacing, alignment: .top)

            if entry.tasks.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "checkmark.circle").font(.title2)
                    Text("Alles erledigt").font(.caption)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(entry.tasks.prefix(count)) { task in
                    row(task, m: m)
                }
                if count < entry.tasks.count {
                    Text("+ \(entry.tasks.count - count) weitere")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(height: m.moreLine, alignment: .leading)
                }
            }
        }
        .clipped()
    }

    private func row(_ task: WidgetTask, m: Metrics) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button(intent: ToggleTaskIntent(taskId: task.id)) {
                Image(systemName: "circle")
                    .font(m.titleFont)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if familyOverride != nil {
                label(task, m: m) // Vorschau-Rendering: ImageRenderer kann keine Links darstellen
            } else {
                Link(destination: DeepLink.task(task.id)) { label(task, m: m) }
                    .foregroundStyle(.primary)
            }
        }
        .padding(.leading, task.isSubtask ? 14 : 0)
    }

    private func label(_ task: WidgetTask, m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(task.title)
                .font(m.titleFont)
                .lineLimit(1)
                .frame(height: m.titleLine, alignment: .leading)
            if m.showDue, let due = task.dueLabel {
                Text(due)
                    .font(m.dueFont)
                    .foregroundStyle(task.overdue ? .red : .secondary)
                    .lineLimit(1)
                    .frame(height: m.dueLine, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
