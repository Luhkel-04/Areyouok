import SwiftUI
import AreyouokCore

struct SelfCheckView: View {
    @Environment(\.appLanguage) private var language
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
                if let alert = SafetyGuardrail.alert(for: feeling, language: language) {
                    Section { SafetyAlertView(advice: alert) }
                }
                activitySection
                Section(language.ui("现在的感觉")) {
                    Picker(language.ui("体感"), selection: Binding(get: { feeling }, set: { selection in
                        feeling = selection
                        if selection == .unwell {
                            noteFocused = false
                            store.reportUnwell()
                        }
                    })) {
                        ForEach(feelingOptions, id: \.self) { Text($0.title(in: language)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if feeling != .unwell {
                    noteSection
                }
                if store.snapshot.suggestsBreathingCheck && feeling != .unwell {
                    Section {
                        Text(language.ui("近期没有 HRV 样本。如有 Apple Watch，可休息时用「正念 → 呼吸」补采，再回到这里刷新。"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(language.ui("即时自查"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(language.ui("关闭")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.ui("完成")) {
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
            Picker(language.ui("场景"), selection: $context) {
                ForEach(ActivityContext.options, id: \.self) { Text($0.title(in: language)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if context == .other {
                TextField(language.ui("输入具体活动，如：通勤、阅读、带娃"), text: $customContext)
                    .onChange(of: customContext) { _, text in
                        if text.count > ActivityContext.customContextCharacterLimit {
                            customContext = ActivityContext.other.normalizedCustomContext(text) ?? ""
                        }
                    }
                    .accessibilityLabel(language.ui("具体活动"))
            }
        } header: {
            Text(language.ui("正在做什么"))
        } footer: {
            if context == .other {
                Text(canSendUserInput && feeling != .unwell ? language.ui("活动名称可发送用于本次解读。") : language.ui("活动名称仅保存在本机。"))
            }
        }
    }

    private var canSendUserInput: Bool {
        store.mockProfile == nil && store.settings.allowsSending && store.settings.allowsSendingUserInput
    }

    private var noteSection: some View {
        Section {
            TextField(language.ui("刚刚发生了什么？"), text: Binding(get: { note }, set: {
                note = String($0.prefix(SelfCheckNote.characterLimit))
            }), axis: .vertical)
            .lineLimit(1...3)
            .focused($noteFocused)
        } header: {
            Text(language.ui("顺口记一句（可选）"))
        } footer: {
            if canSendUserInput {
                Text(feeling == .unreported
                     ? language.ui("目前仅保存在本机。填写体感后，识别到的通用短语可用于本次解读与提取标签。")
                     : language.ui("原文留在本机。识别到的通用短语可用于本次解读与提取标签。"))
            } else {
                Text(language.ui("仅保存在本机记录中，不会上传。"))
            }
        }
    }

    private var feelingOptions: [Feeling] {
        store.snapshot.feeling == .unwell ? [.great, .normal, .tired, .unwell] : [.unreported, .great, .normal, .tired, .unwell]
    }
}

extension ActivityContext {
    static let options: [Self] = [.work, .fitness, .outdoors, .rest, .other]
}
