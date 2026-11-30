import SwiftUI
import AreyouokCore

struct SelfCheckView: View {
    @Environment(\.dismiss) private var dismiss
    let store: AssessmentStore
    @State private var context: ActivityContext = .other
    @State private var feeling: Feeling = .unreported

    var body: some View {
        NavigationStack {
            Form {
                if let alert = SafetyGuardrail.alert(for: feeling) {
                    Section { SafetyAlertView(advice: alert) }
                }
                Section("正在做什么") {
                    Picker("场景", selection: $context) {
                        ForEach(ActivityContext.options, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section("现在的感觉") {
                    Picker("体感", selection: Binding(get: { feeling }, set: { selection in
                        feeling = selection
                        if selection == .unwell { store.reportUnwell() }
                    })) {
                        ForEach(feelingOptions, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if store.snapshot.suggestsBreathingCheck && feeling != .unwell {
                    Section {
                        Text("近期没有 HRV 样本。如有 Apple Watch，可休息时用「正念 → 呼吸」补采，再回到这里刷新。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("即时自查")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        store.runSelfCheck(context: context, feeling: feeling)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                context = store.snapshot.context
                feeling = store.snapshot.feeling
            }
        }
    }

    private var feelingOptions: [Feeling] {
        store.snapshot.feeling == .unwell ? [.normal, .tired, .unwell] : [.unreported, .normal, .tired, .unwell]
    }
}

extension ActivityContext {
    static let options: [Self] = [.work, .fitness, .outdoors, .rest, .other]

    var title: String {
        switch self {
        case .work: "工作"
        case .fitness: "健身"
        case .outdoors: "户外"
        case .rest: "休息"
        case .other: "其他"
        }
    }
}

extension Feeling {
    var title: String {
        switch self {
        case .unreported: "尚未填写"
        case .normal: "状态正常"
        case .tired: "有点疲惫"
        case .unwell: "明显不适"
        }
    }
}
