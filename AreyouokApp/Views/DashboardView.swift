import SwiftUI
import AreyouokCore

struct DashboardView: View {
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
                hero
                if store.snapshot.feeling != .unwell, store.snapshot.score != nil {
                    decisionCard
                }
                if let message = store.healthStatus.message {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(message, systemImage: "heart.text.square")
                            .font(.subheadline)
                        if store.healthStatus == .needsPermission {
                            Button("连接苹果健康") { Task { await store.requestHealthAccess() } }
                                .buttonStyle(.bordered)
                                .disabled(store.isRequestingHealthAccess)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ink.opacity(palette.cardOpacity), in: RoundedRectangle(cornerRadius: 20))
                }
                baselineDetails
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
        .navigationTitle("身体活力")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingCheck) {
            SelfCheckView(store: store)
        }
        .tint(Color(red: 0.15, green: 0.27, blue: 0.23))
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
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(DecisionQuickPrompts.suggestions(for: store.snapshot), id: \.self) { prompt in
                            Button { sendDecision(prompt) } label: {
                                Text(prompt)
                                    .font(.footnote)
                                    .fixedSize()
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(ink.opacity(palette.cardOpacity * 0.7), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                HStack {
                    TextField("输入一句安排", text: Binding(get: { question }, set: {
                        question = String($0.prefix(DecisionPrompt.characterLimit))
                    }))
                    .focused($decisionFocused)
                    .submitLabel(.send)
                    .onSubmit { sendDecision(question) }
                    Button { sendDecision(question) } label: {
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

    private func sendDecision(_ text: String) {
        guard !DecisionPrompt.normalizedQuestion(text).isEmpty else { return }
        decisionFocused = false
        store.askDecision(text)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let score = store.snapshot.score, let level = store.snapshot.level {
                VStack(alignment: .leading, spacing: 1) {
                    if store.snapshot.feeling != .unwell {
                        Text(level.title).font(.headline)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(score, format: .number)
                            .font(.system(size: 90, weight: .light, design: .serif))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.45)
                            .contentTransition(.numericText())
                        Text("/ 100")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(ink.opacity(0.66))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(store.snapshot.feeling == .unwell ? "活力分 \(score)" : "活力分 \(score)，\(level.title)")
                HStack(alignment: .top) {
                    ForEach(dimensions, id: \.self) { dimension in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(dimension.title).font(.caption)
                            dimensionResult(dimension)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if store.snapshot.isLowConfidence {
                    Text("夜间及睡眠依据不足 · 低置信度").font(.footnote)
                }
            } else {
                Text("数据不足")
                    .font(.system(.largeTitle, design: .serif))
                    .padding(.vertical, 12)
            }

            if store.snapshot.feeling != .unwell {
                VStack(alignment: .leading, spacing: 8) {
                    if store.advice.headline != "数据不足" {
                        Text(store.advice.headline).font(.title3.bold())
                    }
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

    private var baselineDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("评分依据").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if store.snapshot.nightGate.isActive {
                let metrics = store.snapshot.nightGate.activeMetrics.map(\.title).joined(separator: "、")
                Text("夜间异常门控 · \(metrics) · 日内恢复加分受限").font(.footnote)
            }
            if !store.snapshot.keyDrivers.isEmpty {
                let drivers = store.snapshot.keyDrivers.map {
                    let name = $0.source == .quickCheck ? "即时检测" : $0.metric.title
                    return "\(name)\($0.scoreChange > 0 ? " ↑" : " ↓")"
                }.joined(separator: "、")
                Text("主要影响 · \(drivers)").font(.footnote)
            }
            ForEach(dimensions, id: \.self) { dimension in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(store.snapshot.evidence.filter { $0.dimension == dimension }, id: \.metric) {
                            evidenceRow($0)
                        }
                        if dimension == .daytime, store.snapshot.napPoints > 0 {
                            Text("小憩 \(signedPoints(store.snapshot.napPoints)) 分").font(.footnote)
                        }
                        if dimension == .sleep, let stages = store.sleep?.stages {
                            Text("核心睡眠 \(Int(stages.coreMinutes.rounded())) 分钟 · 深睡 \(Int(stages.deepMinutes.rounded())) 分钟 · REM \(Int(stages.remMinutes.rounded())) 分钟")
                                .font(.footnote)
                        }
                    }
                    .padding(.top, 12)
                } label: {
                    HStack {
                        Text(dimension.title).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        dimensionResult(dimension)
                    }
                    .font(.subheadline)
                }
                .tint(ink)
                .padding(16)
                .background(ink.opacity(palette.cardOpacity), in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    private var dimensions: [AreyouokCore.Dimension] { [.nightVitals, .sleep, .daytime] }

    @ViewBuilder private func dimensionResult(_ dimension: AreyouokCore.Dimension) -> some View {
        if let score = store.snapshot.presentationValue(for: dimension) {
            let weight = store.snapshot.effectiveWeights[dimension, default: 0]
                .formatted(.percent.precision(.fractionLength(0...1)))
            Text("\(Int(score.rounded())) 分 · \(weight)")
                .font(.footnote.monospacedDigit())
                .accessibilityLabel("\(Int(score.rounded())) 分，生效权重 \(weight)")
        } else {
            Text("依据不足").font(.footnote)
        }
    }

    private func evidenceRow(_ evidence: MetricEvidence) -> some View {
        let baseline = evidence.baseline
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(evidence.source == .quickCheck ? "即时检测 · 心率" : evidence.metric.title)
                if let value = evidence.value {
                    Spacer(minLength: 8)
                    Text("\(value.formatted(.number.precision(.fractionLength(0...2)))) \(evidence.metric.unit)")
                        .monospacedDigit()
                }
            }
            .font(.subheadline.weight(.medium))
            if evidence.dimension == .daytime, let start = evidence.windowStart, let end = evidence.sampledAt {
                if evidence.source == .samples {
                    let minutes = Int(end.timeIntervalSince(start) / 60)
                    let windows = evidence.windowCount > 0 ? " · \(evidence.windowCount) 个五分钟窗口" : ""
                    Text("覆盖 \(minutes) 分钟 · \(evidence.sampleCount) 个读数\(windows)")
                }
                if evidence.influence > 0 {
                    if evidence.isSpikeSuppressed { Text("短时波动已平滑") }
                    if evidence.metric == .hrvSDNN {
                        let rmssd = store.snapshot.evidence.first { $0.dimension == .daytime && $0.metric == .hrvRMSSD }
                        Text(rmssd.map { $0.influence > 0 } == true ? "RMSSD 新鲜度下降，SDNN 平滑接续" : "暂无可用日内 RMSSD，采用 SDNN")
                    }
                }
            }
            if evidence.dimension == .nightVitals, evidence.sampleCount > 0 {
                if evidence.metric == .hrvSDNN, evidence.influence > 0 { Text("本夜未读到可用 RMSSD，采用 SDNN") }
                if evidence.metric == .restingHeartRate {
                    Text("日级中位数 · 共 \(evidence.sampleCount) 个样本")
                } else if evidence.hrvWindowCount > 0 {
                    let window = evidence.estimatedNight ? "估算夜间窗口" : "整夜对数中位数"
                    Text("\(window) · \(evidence.sampleCount) 个读数 · \(evidence.hrvWindowCount) 个五分钟窗口")
                } else {
                    let window = evidence.estimatedNight ? "估算夜间窗口 · 中位数" : "整夜中位数"
                    Text("\(window) · 共 \(evidence.sampleCount) 个样本")
                }
            }
            if evidence.influence > 0 {
                if evidence.dimension == .daytime, evidence.scoreChange > 0, store.snapshot.nightGate.isActive {
                    Text("恢复偏佳 · 受夜间门控限制")
                } else {
                    Text(evidence.impact.title)
                }
            }
            if let date = evidence.sampledAt {
                let relative = store.snapshot.assessedAt.timeIntervalSince(date)
                let status = evidence.freshness == .stale && evidence.influence == 0 ? "已过期" : evidence.freshness.title
                Text("\(status) · \(date.formatted(date: .abbreviated, time: .shortened)) · \(ageLabel(relative))")
            } else {
                Text("暂无样本")
            }
            if let center = baseline.center {
                Text("基线 \(center.formatted(.number.precision(.fractionLength(0...2)))) \(evidence.metric.unit)")
            }
            if baseline.isDrifted, let personal = baseline.personalCenter {
                Text("个人中位数 \(personal.formatted(.number.precision(.fractionLength(0...2)))) \(evidence.metric.unit) · 已校正基线漂移")
            }
            if let deviation = evidence.deviation {
                Text("偏离基线 \(deviation.formatted(.number.precision(.fractionLength(1)))) 个波动尺度")
            }
            if let note = baseline.progressNote { Text(note) }
        }
        .font(.footnote)
    }

    private func ageLabel(_ age: TimeInterval) -> String {
        let minutes = max(0, Int(age / 60))
        if minutes == 0 { return "不到 1 分钟前" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if minutes < 1440 { return "\(minutes / 60) 小时前" }
        return "\(minutes / 1440) 天前"
    }

    private func signedPoints(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))
    }
}

private struct VitalityBackground: View {
    let palette: SRGBColor

    var body: some View {
        let tint = Color(red: palette.red, green: palette.green, blue: palette.blue)
        let paper = Color(red: 0.98, green: 0.96, blue: 0.92)
        if #available(iOS 18, *) {
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.5, 0], [1, 0], [0, 0.46], [0.59, 0.36], [1, 0.54],
                                  [0, 1], [0.5, 1], [1, 1]],
                         colors: [tint, tint, paper, tint, paper, tint, paper, paper, paper])
        } else {
            ZStack {
                LinearGradient(colors: [tint, paper], startPoint: .topLeading, endPoint: .bottom)
                RadialGradient(colors: [paper.opacity(0.9), paper.opacity(0)], center: .topTrailing,
                               startRadius: 30, endRadius: 360)
            }
        }
    }
}

struct SafetyAlertView: View {
    let advice: VitalityAdvice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(advice.headline, systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(advice.actionAdvice, id: \.self) { Text($0).font(.subheadline) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color(red: 0.33, green: 0.09, blue: 0.06))
        .background(Color(red: 1, green: 0.87, blue: 0.79), in: RoundedRectangle(cornerRadius: 18))
    }
}

extension AssessmentStore.HealthStatus {
    var message: String? {
        switch self {
        case .needsPermission: "连接苹果健康后，就能在手机上计算活力分。"
        case .unavailable: "这台设备的 HealthKit 不可用。可在设置中试用模拟数据。"
        case .reading: "正在读取健康样本…"
        case .ready: nil
        case .protectedData: "健康数据暂时受保护。解锁后会补读。"
        case .failed: "暂时无法读取健康数据。可以下拉重试，或在设置中检查权限。"
        }
    }
}

extension VitalityLevel {
    var title: String {
        switch self {
        case .peak: "活力充沛"
        case .good: "状态良好"
        case .moderate: "精力一般"
        case .rest: "需要休息"
        }
    }
}

extension AreyouokCore.Dimension {
    var title: String {
        switch self {
        case .sleep: "睡眠恢复"
        case .nightVitals: "夜间生命体征"
        case .daytime: "日内状态"
        }
    }
}

extension Freshness {
    var title: String {
        switch self {
        case .realtime: "实时"
        case .recent: "近期"
        case .stale: "较早"
        case .overnight: "夜间"
        case .daily: "日级记录"
        case .missing: "暂无"
        }
    }
}

private extension MetricEvidence.Impact {
    var title: String {
        switch self {
        case .favorable: "恢复偏佳 · 加分"
        case .neutral: "正常范围内"
        case .mild: "轻度偏离 · 扣分"
        case .marked: "明显偏离 · 扣分"
        case .noBonus: "该方向未计加减分"
        case .unavailable: "依据不足"
        }
    }
}

extension Metric {
    var title: String {
        switch self {
        case .sleepMinutes: "睡眠时长"
        case .awakeMinutes: "夜间觉醒"
        case .restingHeartRate: "日级静息心率"
        case .respiratoryRate: "呼吸频率"
        case .oxygenPercent: "血氧饱和度"
        case .wristTemperature: "睡眠手腕温度"
        case .heartRate: "心率"
        case .hrvSDNN: "HRV · SDNN"
        case .hrvRMSSD: "HRV · RMSSD"
        }
    }

    var unit: String {
        switch self {
        case .sleepMinutes, .awakeMinutes: "分钟"
        case .restingHeartRate, .heartRate: "次/分钟"
        case .respiratoryRate: "次/分钟"
        case .oxygenPercent: "%"
        case .wristTemperature: "°C"
        case .hrvSDNN, .hrvRMSSD: "毫秒"
        }
    }
}
