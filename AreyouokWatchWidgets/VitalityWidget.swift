import AreyouokCore
import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetVitalitySnapshot?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, snapshot: WidgetSnapshotStore.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(date: .now, snapshot: WidgetSnapshotStore.read())
        var entries = [entry]
        if let snapshot = entry.snapshot, snapshot.display(at: entry.date) == .current {
            entries.append(Entry(date: snapshot.expiresAt, snapshot: snapshot))
        }
        completion(Timeline(entries: entries, policy: .after(entry.date.addingTimeInterval(3600))))
    }
}

private struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        Group {
            switch entry.snapshot?.display(at: entry.date) ?? .missing {
            case .alert: label("先休息", symbol: "exclamationmark.triangle.fill", detail: SafetyGuardrail.alert(for: .unwell)?.headline)
            case .missing: label("数据不足", symbol: "minus", detail: nil)
            case .stale: label("已过期", symbol: "clock", detail: entry.snapshot?.score.map { "上次 \($0) 分" })
            case .current:
                if let snapshot = entry.snapshot, let score = snapshot.score { scored(snapshot, score: score) }
            }
        }
        .privacySensitive()
        .containerBackground(.fill.tertiary, for: .widget)
    }

    @ViewBuilder private func label(_ title: String, symbol: String, detail: String?) -> some View {
        switch family {
        case .accessoryCorner: Image(systemName: symbol).widgetLabel { Text(title) }
        case .accessoryCircular:
            VStack(spacing: 0) { Image(systemName: symbol); Text(title).font(.system(size: 9)) }
        default:
            VStack(alignment: .leading) {
                Label(title, systemImage: symbol).font(.headline)
                if let detail { Text(detail).font(.caption2).lineLimit(2) }
                if let stamp = entry.snapshot?.updatedAt { Text(stamp, style: .time).font(.caption2) }
            }
        }
    }

    @ViewBuilder private func scored(_ snapshot: WidgetVitalitySnapshot, score: Int) -> some View {
        let rgb = OKLCHColorInterpolator.accentColor(for: Double(score))
        let tint = Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        switch family {
        case .accessoryCorner:
            Text("\(score)").widgetCurvesContent()
                .widgetLabel { Gauge(value: Double(score), in: 0...100) { Text("活力") }.tint(tint) }
        case .accessoryCircular:
            Gauge(value: Double(score), in: 0...100) { Text("活力") }
                currentValueLabel: { Text("\(score)").monospacedDigit() }
                .gaugeStyle(.accessoryCircularCapacity).tint(tint)
        default:
            VStack(alignment: .leading, spacing: 0) {
                Text("\(score) · \(snapshot.level?.statusWord ?? "")").font(.headline)
                Text(snapshot.shortAdvice).font(.caption2).lineLimit(1)
                HStack(spacing: 2) { Text("更新"); Text(snapshot.updatedAt, style: .time) }.font(.caption2)
            }
        }
    }
}

@main
struct VitalityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotStore.kind, provider: Provider()) { ComplicationView(entry: $0) }
            .configurationDisplayName("身体活力")
            .description("显示最近一次活力评估。")
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
}
