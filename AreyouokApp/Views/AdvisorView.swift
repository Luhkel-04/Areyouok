import SwiftUI
import AreyouokCore

struct AdvisorView: View {
    let store: AssessmentStore
    let openSettings: () -> Void
    @Environment(\.isDockHidden) private var isDockHidden
    @FocusState private var decisionFocused: Bool
    @State private var showingCheck = false
    @State private var question = ""

    private var palette: SRGBColor { OKLCHColorInterpolator.color(for: Double(store.snapshot.score ?? 0)) }
    private var ink: Color { palette.prefersDarkText ? .black : .white }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                    SafetyAlertView(advice: alert)
                }
                if let profile = store.mockProfile {
                    Label("模拟数据 · \(profile.title)", systemImage: "testtube.2")
                        .font(.footnote.weight(.semibold))
                }
                adviceAndSelfCheck
                if store.snapshot.feeling != .unwell, store.snapshot.score != nil {
                    decisionCard
                }
                Text(SafetyGuardrail.disclaimer)
                    .font(.footnote)
                    .foregroundStyle(ink.opacity(0.70))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background {
            VitalityBackground(palette: palette)
                .ignoresSafeArea()
        }
        .foregroundStyle(ink)
        .refreshable { await store.refreshForeground() }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: decisionFocused) { _, focused in
            isDockHidden.wrappedValue = focused
        }
        .onDisappear {
            if decisionFocused {
                decisionFocused = false
                isDockHidden.wrappedValue = false
            }
        }
        .navigationTitle("建议与自查")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingCheck) {
            SelfCheckView(store: store)
        }
        .tint(Color(red: 0.15, green: 0.27, blue: 0.23))
    }

    private var adviceAndSelfCheck: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.snapshot.feeling != .unwell {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.advice.headline).font(.title3.bold())
                    if store.advice.summary != store.advice.dataConfidenceNote {
                        Text(store.advice.summary).font(.subheadline)
                    }
                    ForEach(Array(store.advice.actionAdvice.prefix(2).enumerated()), id: \.offset) { _, action in
                        Label(action, systemImage: "arrow.right")
                            .font(.subheadline)
                    }
                    Text(store.advice.dataConfidenceNote)
                        .font(.footnote)
                        .foregroundStyle(ink.opacity(0.73))
                    adviceStatus
                }
                if let insight = store.advice.mismatchInsight, !insight.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("体感与分数有反差").font(.subheadline.weight(.semibold))
                        Text(insight).font(.subheadline)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ink.opacity(palette.cardOpacity * 0.6), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            Button {
                decisionFocused = false
                showingCheck = true
            } label: {
                HStack {
                    Text("我现在怎么样？")
                    Spacer(minLength: 12)
                    Image(systemName: "arrow.up.right")
                }
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(Color(red: 0.12, green: 0.20, blue: 0.17), in: RoundedRectangle(cornerRadius: 17))
            }
            .buttonStyle(.plain)

            if let date = store.lastReadAt {
                Label {
                    Text("上次读取 \(date.formatted(date: .abbreviated, time: .shortened))")
                } icon: {
                    Image(systemName: "clock")
                }
                .font(.footnote)
                .foregroundStyle(ink.opacity(0.70))
            }
            if store.snapshot.suggestsBreathingCheck && store.lastReadAt != nil && store.snapshot.feeling != .unwell {
                Text("近期没有 HRV 样本。休息时可用 Apple Watch 的「正念 → 呼吸」补采。")
                    .font(.footnote)
                    .foregroundStyle(ink.opacity(0.74))
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.opacity(palette.cardOpacity * 0.45), in: RoundedRectangle(cornerRadius: 26))
    }

    @ViewBuilder private var adviceStatus: some View {
        if store.isSelfChecking {
            ProgressView("正在更新本地结果").font(.footnote)
        } else {
            switch store.adviceStatus {
            case .local(let message):
                Text(message.map { "本地建议 · \($0)" } ?? "本地建议")
                    .font(.footnote.weight(.semibold))
            case .loading:
                ProgressView("正在获取 DeepSeek 解读").font(.footnote)
            case .remote:
                Label("DeepSeek 解读", systemImage: "sparkles").font(.footnote.weight(.semibold))
            }
        }
    }

    private var decisionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("问一问：")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let message = store.decisionUnavailableMessage {
                Button(action: openSettings) {
                    Label(message, systemImage: "arrow.up.right")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
            } else {
                HStack {
                    TextField("输入一句安排", text: Binding(get: { question }, set: {
                        question = String($0.prefix(DecisionPrompt.characterLimit))
                    }))
                    .focused($decisionFocused)
                    .submitLabel(.send)
                    .onSubmit { sendDecision() }
                    Button { sendDecision() } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(DecisionPrompt.normalizedQuestion(question).isEmpty)
                    .accessibilityLabel("发送提问")
                }
                .padding(.leading, 12)
                .background(ink.opacity(palette.cardOpacity * 0.7), in: RoundedRectangle(cornerRadius: 12))
                decisionReply
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.opacity(palette.cardOpacity * 0.55), in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private var decisionReply: some View {
        switch store.decisionState {
        case .idle:
            EmptyView()
        case .loading(let question):
            VStack(alignment: .leading, spacing: 8) {
                Text(question).font(.subheadline)
                HStack {
                    ProgressView("正在判断这个安排…").font(.footnote)
                    Spacer()
                    Button("取消") { store.clearDecision() }.font(.footnote)
                }
            }
        case .loaded(let question, let advice):
            VStack(alignment: .leading, spacing: 8) {
                Text(question).font(.subheadline)
                HStack {
                    Text(decisionTitle(advice.verdict))
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ink.opacity(palette.cardOpacity), in: Capsule())
                    Spacer()
                    Button("收起") { store.clearDecision() }.font(.footnote)
                }
                Text(advice.reason).font(.subheadline)
                Text(advice.suggestion).font(.subheadline.weight(.medium))
            }
        case .failed(let message):
            HStack {
                Text(message).font(.footnote)
                Spacer()
                Button("收起") { store.clearDecision() }.font(.footnote)
            }
        }
    }

    private func decisionTitle(_ verdict: DecisionVerdict) -> String {
        switch verdict {
        case .go: "放行"
        case .modify: "建议降强度"
        case .skip: "建议跳过"
        }
    }

    private func sendDecision() {
        guard !DecisionPrompt.normalizedQuestion(question).isEmpty else { return }
        decisionFocused = false
        store.askDecision(question)
    }
}
