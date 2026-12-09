import SwiftUI
import AreyouokCore

struct AIAssistantOverlayView: View {
    let store: AssessmentStore
    let isPresented: Bool
    let ringCenterY: CGFloat
    let close: () -> Void
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let fromAbove = ringCenterY < geometry.frame(in: .global).midY
            ZStack {
                if isPresented {
                    Color.black.opacity(0.24)
                        .ignoresSafeArea()
                        .onTapGesture(perform: close)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                        .zIndex(1)

                    AIAssistantCard(store: store, close: close, openSettings: openSettings)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(maxHeight: geometry.size.height)
                        .transition(cardTransition(fromAbove: fromAbove))
                        .zIndex(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.easeInOut(duration: 0.22), value: isPresented)
        .allowsHitTesting(isPresented)
    }

    private func cardTransition(fromAbove: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let position = AnyTransition.offset(x: 0, y: fromAbove ? -20 : 20)
            .combined(with: .scale(scale: 0.86, anchor: fromAbove ? .top : .bottom))
        return .asymmetric(
            insertion: position.combined(with: .opacity).animation(.spring(response: 0.38, dampingFraction: 0.78)),
            removal: position.combined(with: .opacity).animation(.easeInOut(duration: 0.20))
        )
    }
}

private struct AIAssistantCard: View {
    let store: AssessmentStore
    let close: () -> Void
    let openSettings: () -> Void

    private enum Module: String, CaseIterable {
        case check = "当前状态"
        case decision = "问一问"
        case metrics = "数据分析"
        case plan = "改进计划"
    }

    @State private var module: Module = .check
    @State private var horizon: ImprovementPlanHorizon = .shortTerm
    @State private var windowDays = 7
    @State private var contentHeight: CGFloat = 0
    @State private var showingCheck = false
    @State private var question = ""
    @FocusState private var decisionFocused: Bool
    @AccessibilityFocusState private var headingFocused: Bool

    private var palette: SRGBColor { OKLCHColorInterpolator.color(for: Double(store.snapshot.score ?? 0)) }
    private var ink: Color { .primary }
    private var alert: VitalityAdvice? { SafetyGuardrail.alert(for: store.snapshot.feeling) }
    private var planRequest: AssessmentStore.AssistantRequest {
        horizon == .shortTerm ? .shortTerm : .longTerm(days: windowDays)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("AI 助手", systemImage: "sparkles")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭 AI 助手")
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let alert {
                        SafetyAlertView(advice: alert)
                        adviceAndSelfCheck
                    } else {
                        moduleButtons
                        switch module {
                        case .check: adviceAndSelfCheck
                        case .decision:
                            if store.snapshot.score == nil { missingScore } else { decisionCard }
                        case .metrics:
                            generationPanel(.metricsAnalysis, state: store.metricsAnalysisState, title: "分析三维数据")
                        case .plan: planPanel
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .frame(idealHeight: contentHeight, maxHeight: contentHeight > 0 ? contentHeight : nil)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: 500)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.17), radius: 24, y: 10)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .onAppear { headingFocused = true }
        .onChange(of: store.snapshot.feeling) { _, feeling in
            if feeling == .unwell {
                module = .check
                decisionFocused = false
                question = ""
            }
        }
        .sheet(isPresented: $showingCheck) { SelfCheckView(store: store) }
    }

    private var moduleButtons: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
            ForEach(Module.allCases, id: \.self) { item in
                Button {
                    decisionFocused = false
                    module = item
                } label: {
                    Text(item.rawValue)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(.primary.opacity(module == item ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(module == item ? .isSelected : [])
            }
        }
    }

    private var missingScore: some View {
        Text("目前没有可用活力分。读取健康数据后可再试。").font(.subheadline)
    }

    private var planPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("计划类型", selection: $horizon) {
                Text("短线恢复").tag(ImprovementPlanHorizon.shortTerm)
                Text("长线规划").tag(ImprovementPlanHorizon.longTerm)
            }
            .pickerStyle(.segmented)
            if horizon == .longTerm {
                Picker("回顾周期", selection: $windowDays) {
                    Text("近 7 天").tag(7)
                    Text("近 14 天").tag(14)
                }
                let count = store.trendWindow(days: windowDays).records.count
                if count < TrendSummary.minimumDays {
                    Text("近 \(windowDays) 天有 \(count) 天有效记录。未满 3 天时，仅提供保守的恢复和记录步骤。")
                        .font(.footnote)
                }
            }
            generationPanel(planRequest, state: store.improvementPlanState(for: planRequest), title: "生成计划")
        }
    }

    @ViewBuilder private func generationPanel(_ request: AssessmentStore.AssistantRequest, state: AssessmentStore.AssistantState,
                                              title: String) -> some View {
        if store.snapshot.score == nil {
            missingScore
        } else if let message = store.assistantUnavailableMessage {
            Button(action: openSettings) { Label(message, systemImage: "arrow.up.right") }
                .font(.subheadline)
        } else {
            if case .loading = state {
                HStack {
                    ProgressView("正在生成…")
                    Spacer()
                    Button("取消") { store.cancel(request) }
                }
            } else {
                Button(title) { store.generate(request) }.buttonStyle(.borderedProminent)
            }
            switch state {
            case .loaded(let payload): InboxPayloadView(payload: payload)
            case .failed(let message): Text(message).font(.footnote)
            case .idle, .loading: EmptyView()
            }
        }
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

            if store.snapshot.feeling != .unwell, let date = store.lastReadAt {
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
                    Text(advice.verdict.title)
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

    private func sendDecision() {
        guard !DecisionPrompt.normalizedQuestion(question).isEmpty else { return }
        decisionFocused = false
        store.askDecision(question)
    }
}
