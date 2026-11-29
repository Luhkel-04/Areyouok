import AreyouokCore
import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry {
    let date: Date
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

@main
struct VitalityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Vitality", provider: Provider()) { _ in
            Text("数据不足")
                .containerBackground(.fill.tertiary, for: .widget)
                .accessibilityHint(SafetyGuardrail.disclaimer)
        }
        .configurationDisplayName("身体活力")
        .description("显示最近一次活力评估。")
        .supportedFamilies([.accessoryRectangular])
    }
}
