import SwiftUI
import AreyouokCore

struct WatchSelfCheckView: View {
    let store: WatchAssessmentStore
    @Environment(\.dismiss) private var dismiss
    @State private var feeling = Feeling.normal
    @State private var context = ActivityContext.rest

    var body: some View {
        Form {
            Picker("体感", selection: $feeling) {
                Text("状态绝佳").tag(Feeling.great)
                Text("状态正常").tag(Feeling.normal)
                Text("有点疲惫").tag(Feeling.tired)
                Text("明显不适").tag(Feeling.unwell)
            }
            if let alert = SafetyGuardrail.alert(for: feeling) { Text(alert.headline).font(.caption) }
            Picker("场景", selection: $context) {
                Text("工作").tag(ActivityContext.work)
                Text("健身").tag(ActivityContext.fitness)
                Text("户外").tag(ActivityContext.outdoors)
                Text("休息").tag(ActivityContext.rest)
                Text("其他").tag(ActivityContext.other)
            }
            Button("确认体感") {
                if store.submit(context: context, feeling: feeling) { dismiss() }
            }
            if let issue = store.storageIssue { Text(issue).font(.caption) }
        }
        .navigationTitle("体感自查")
        .onAppear {
            if store.snapshot.feeling != .unreported { feeling = store.snapshot.feeling }
            context = store.snapshot.context
        }
    }
}
