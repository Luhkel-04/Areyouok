import SwiftUI
import AreyouokCore

struct SelfCheckView: View {
    @Environment(\.dismiss) private var dismiss
    let store: AssessmentStore
    @State private var context: ActivityContext = .other
    @State private var customContext = ""
    @State private var feeling: Feeling = .unreported
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let alert = SafetyGuardrail.alert(for: feeling) {
                    Section { SafetyAlertView(advice: alert) }
                }
                activitySection
                Section("现在的感觉") {
                    Picker("体感", selection: Binding(get: { feeling }, set: { selection in
                        feeling = selection
                        if selection == .unwell {
                            noteFocused = false
                            store.reportUnwell()
                        }
                    })) {
                        ForEach(feelingOptions, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if feeling != .unwell {
                    noteSection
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
                        store.runSelfCheck(context: context, feeling: feeling, note: note, customContext: customContext)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                context = store.snapshot.context
                customContext = store.savedCustomContext() ?? ""
                feeling = store.snapshot.feeling
            }
        }
    }

    private var activitySection: some View {
        Section {
            Picker("场景", selection: $context) {
                ForEach(ActivityContext.options, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if context == .other {
                TextField("输入具体活动，如：通勤、阅读、带娃", text: $customContext)
                    .onChange(of: customContext) { _, text in
                        if text.count > ActivityContext.customContextCharacterLimit {
                            customContext = ActivityContext.other.normalizedCustomContext(text) ?? ""
                        }
                    }
                    .accessibilityLabel("具体活动")
            }
        } header: {
            Text("正在做什么")
        } footer: {
            if context == .other {
                Text(canSendUserInput && feeling != .unwell ? "活动名称可发送用于本次解读。" : "活动名称仅保存在本机。")
            }
        }
    }

    private var canSendUserInput: Bool {
        store.mockProfile == nil && store.settings.allowsSending && store.settings.allowsSendingUserInput
    }

    private var noteSection: some View {
        Section {
            TextField("刚刚发生了什么？", text: Binding(get: { note }, set: {
                note = String($0.prefix(SelfCheckNote.characterLimit))
            }), axis: .vertical)
            .lineLimit(1...3)
            .focused($noteFocused)
        } header: {
            Text("顺口记一句（可选）")
        } footer: {
            if canSendUserInput {
                Text(feeling == .unreported
                     ? "目前仅保存在本机。填写体感后，识别到的通用短语可用于本次解读与提取标签。"
                     : "原文留在本机。识别到的通用短语可用于本次解读与提取标签。")
            } else {
                Text("仅保存在本机记录中，不会上传。")
            }
        }
    }

    private var feelingOptions: [Feeling] {
        store.snapshot.feeling == .unwell ? [.great, .normal, .tired, .unwell] : [.unreported, .great, .normal, .tired, .unwell]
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
        case .great: "状态绝佳"
        case .normal: "状态正常"
        case .tired: "有点疲惫"
        case .unwell: "明显不适"
        }
    }
}
