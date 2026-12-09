import SwiftUI
import AreyouokCore

private extension WorkoutLoadLevel {
    var title: String {
        switch self {
        case .none: "无"
        case .light: "偏低"
        case .moderate: "适中"
        case .high: "偏高"
        case .excessive: "很高"
        }
    }
}

private extension WorkoutCategory {
    var title: String {
        switch self {
        case .cardio: "有氧训练"
        case .strength: "力量训练"
        case .hiit: "高强度训练"
        case .mixed: "综合运动"
        case .recovery: "轻量恢复活动"
        }
    }
}

struct DashboardView: View {
    let store: AssessmentStore
    let openSettings: () -> Void
    @Environment(\.isDockHidden) private var isDockHidden
    @State private var showingAssistant = false
    @State private var chargeStarted: Date?
    @State private var ringCenterY: CGFloat = 0
    @State private var assistantActivations = 0
    @AccessibilityFocusState private var ringFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                scoreRing
                workoutLoadCard
                if store.mockProfile == nil,
                   store.healthStatus == .ready, store.needsAdditionalHealthAccess {
                    Button {
                        Task { await store.requestHealthAccess() }
                    } label: {
                        Label("补充连接苹果健康（训练与活动消耗）", systemImage: "heart.text.square")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isRequestingHealthAccess)
                } else if let message = store.healthStatus.message {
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
        .accessibilityHidden(showingAssistant)
        .allowsHitTesting(!showingAssistant)
        .overlay {
            AIAssistantOverlayView(store: store, isPresented: showingAssistant, ringCenterY: ringCenterY,
                                   close: closeAssistant) {
                closeAssistant()
                openSettings()
            }
        }
        .toolbar(showingAssistant ? .hidden : .visible, for: .navigationBar)
        .sensoryFeedback(.impact(weight: .light), trigger: assistantActivations)
        .foregroundStyle(ink)
        .refreshable { await store.refreshForeground() }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("身体活力")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .tint(Color(red: 0.15, green: 0.27, blue: 0.23))
    }

    private var scoreRing: some View {
        let score = store.snapshot.score
        let progress = CGFloat(min(100, max(0, score ?? 0))) / 100
        let accent = OKLCHColorInterpolator.accentColor(for: Double(score ?? 0))
        let ringColor = Color(red: accent.red, green: accent.green, blue: accent.blue)
        let stroke = StrokeStyle(lineWidth: 16, lineCap: .round)

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(ringColor.opacity(0.16), style: stroke)
                    .accessibilityHidden(true)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(ringColor, style: stroke)
                    .rotationEffect(.degrees(-90))
                    .opacity(progress > 0 ? 1 : 0)
                    .accessibilityHidden(true)

                if let score {
                    Text(score, format: .number)
                        .font(.system(size: 88, weight: .light, design: .serif))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .accessibilityLabel("活力分 \(score)")
                } else {
                    Text("数据不足")
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 20)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 220)
            .overlay {
                OrbitParticles(score: score, color: ringColor, chargeStarted: chargeStarted, paused: showingAssistant)
                    .padding(-22)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).midY }) { ringCenterY = $0 }
            .scaleEffect(!reduceMotion && chargeStarted != nil ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: chargeStarted != nil)
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0.45, perform: openAssistant) { pressing in
                chargeStarted = pressing ? Date() : nil
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: score)

            if store.snapshot.feeling != .unwell, let level = store.snapshot.level {
                Text(level.title).font(.headline)
            }
            Text("长按圆环唤醒 AI 助手")
                .font(.footnote)
                .foregroundStyle(ink.opacity(0.70))
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityFocused($ringFocused)
        .accessibilityAction { openAssistant() }
        .accessibilityAction(named: "打开 AI 助手") { openAssistant() }
    }

    private func openAssistant() {
        guard !showingAssistant else { return }
        chargeStarted = nil
        assistantActivations += 1
        isDockHidden.wrappedValue = true
        showingAssistant = true
    }

    private func closeAssistant() {
        showingAssistant = false
        isDockHidden.wrappedValue = false
        ringFocused = true
    }

    private var workoutLoadCard: some View {
        let load = store.snapshot.workoutLoad
        let todayLevel = load?.todayLevel ?? .none
        let recovering = (load?.daytimePenalty ?? 0) > 0
        let recordedWorkout = (load?.todayWorkoutCount ?? 0) > 0
        let hasActivityToday = recordedWorkout || load?.hasImplicitActivityToday == true
        let title = hasActivityToday ? "今日负荷 · \(todayLevel.title)" : "今日负荷 · 暂无记录"
        let end = recordedWorkout ? load?.latestWorkoutEndedAt : load?.latestActivityEndedAt
        let fromRings = !recordedWorkout && load?.latestActivitySource == .activityRings
        let source = fromRings ? "活动圆环消耗" : load?.latestWorkoutCategory?.title
        let recovery = fromRings || load?.latestImplicitActivityEndedAt != nil ? "近期活动仍在恢复" : "近期训练仍在恢复"
        let detail = end.flatMap { date -> String? in
            guard hasActivityToday || recovering, let source else { return nil }
            let age = ageLabel(store.snapshot.assessedAt.timeIntervalSince(date))
            return "\(age) · \(source) · \(recovering ? recovery : "当前无扣分")"
        }

        return VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: "figure.run").font(.subheadline.weight(.semibold))
            if let detail { Text(detail).font(.footnote) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.opacity(palette.cardOpacity), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: "，"))
    }

    private var baselineDetails: some View {
        let drivers = store.snapshot.keyDrivers.map {
            let name = $0.source == .quickCheck ? "即时检测" : $0.metric.title
            return "\(name)\($0.scoreChange > 0 ? " ↑" : " ↓")"
        }
        let workout = (store.snapshot.workoutLoad?.daytimePenalty ?? 0) >= 1 ? ["运动残余负荷 ↓"] : []
        let summary = (workout + drivers).prefix(3).joined(separator: "、")
        return VStack(alignment: .leading, spacing: 14) {
            Text("评分依据").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if store.snapshot.score != nil, store.snapshot.isLowConfidence {
                Text("夜间及睡眠依据不足 · 低置信度").font(.footnote)
            }
            if store.snapshot.nightGate.isActive {
                let metrics = store.snapshot.nightGate.activeMetrics.map(\.title).joined(separator: "、")
                Text("夜间异常门控 · \(metrics) · 日内恢复加分受限").font(.footnote)
            }
            if !summary.isEmpty {
                Text("主要影响 · \(summary)").font(.footnote)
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
                        if dimension == .daytime, let load = store.snapshot.workoutLoad,
                           load.daytimePenalty > 0, let end = store.snapshot.workoutEvidenceAt {
                            let age = ageLabel(store.snapshot.assessedAt.timeIntervalSince(end))
                            let points = load.daytimePenalty.formatted(.number.precision(.fractionLength(0...1)))
                            let deduction = load.daytimePenalty < 0.1 ? "扣分不到 0.1" : "−\(points)"
                            Text("近期运动残余负荷 \(deduction) 分 · \(age)").font(.footnote)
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
        VStack(alignment: .leading, spacing: 4) {
            evidenceHeader(evidence)
            evidenceDetails(evidence)
                .padding(.horizontal, 10)
                .foregroundStyle(ink.opacity(0.72))
        }
    }

    private func evidenceHeader(_ evidence: MetricEvidence) -> some View {
        let isCapped = evidence.dimension == .daytime && evidence.scoreChange > 0 && store.snapshot.nightGate.isActive
        let impact = isCapped ? "恢复偏佳 · 受夜间门控限制" : evidence.impact.title
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    evidenceName(evidence)
                    Spacer(minLength: 0)
                    evidenceValue(evidence)
                }
                VStack(alignment: .leading, spacing: 3) {
                    evidenceName(evidence)
                    evidenceValue(evidence)
                }
            }
            .font(.subheadline.weight(.semibold))
            Text(impact)
                .font(.footnote.weight(.medium))
                .foregroundStyle(ink.opacity(0.86))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.opacity(palette.cardOpacity * 0.92), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func evidenceName(_ evidence: MetricEvidence) -> Text {
        Text(evidence.source == .quickCheck ? "即时检测 · 心率" : evidence.metric.title)
    }

    private func evidenceValue(_ evidence: MetricEvidence) -> Text {
        guard let value = evidence.value else { return Text("—") }
        return Text("\(value.formatted(.number.precision(.fractionLength(0...2)))) \(evidence.metric.unit)")
            .monospacedDigit()
    }

    private func evidenceDetails(_ evidence: MetricEvidence) -> some View {
        let baseline = evidence.baseline
        return VStack(alignment: .leading, spacing: 4) {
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

struct VitalityBackground: View {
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

private struct OrbitParticles: View {
    let score: Int?
    let color: Color
    let chargeStarted: Date?
    let paused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orbitOrigin = Date()
    @State private var orbitAngle = 0.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || paused)) { timeline in
            Canvas { context, size in
                let level = vitality(for: score)
                let count = level < 0.5 ? 8 + 8 * level : 12 + 44 * (level - 0.5)
                let angle = reduceMotion ? 0 : orbitAngle + max(0, timeline.date.timeIntervalSince(orbitOrigin)) * speed(for: score)
                let hold = chargeStarted.map { timeline.date.timeIntervalSince($0) / 0.45 } ?? 0
                let charge = reduceMotion ? 0 : min(1, max(0, hold))
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                for index in 0..<Int(count.rounded(.up)) {
                    // Keep positions evenly distributed as dots are added to the orbit.
                    let phase = Double(index) * 2.39996 + (angle + 0.24 * charge * charge) * (index.isMultiple(of: 3) ? 0.83 : 1)
                    let radius = min(size.width, size.height) / 2 - 5 - Double(index % 4) * 2.7 - 7 * charge
                    let point = CGPoint(x: center.x + cos(phase) * radius, y: center.y + sin(phase) * radius)
                    let dot = 0.8 + Double((index * 7) % 6) * 0.22
                    let opacity = min(1, count - Double(index)) * (0.17 + 0.06 * Double(index % 4) + 0.16 * charge)
                    let bounds = CGRect(x: point.x - dot, y: point.y - dot, width: dot * 2, height: dot * 2)
                    if index.isMultiple(of: 3) {
                        context.fill(Path(ellipseIn: bounds.insetBy(dx: -1.8, dy: -1.8)), with: .color(color.opacity(opacity * 0.20)))
                    }
                    context.fill(Path(ellipseIn: bounds), with: .color(color.opacity(opacity)))
                }
            }
        }
        .onChange(of: score) { old, _ in
            let now = Date()
            orbitAngle += max(0, now.timeIntervalSince(orbitOrigin)) * speed(for: old)
            orbitOrigin = now
        }
    }

    private func vitality(for score: Int?) -> Double { Double(min(100, max(0, score ?? 0))) / 100 }

    private func speed(for score: Int?) -> Double {
        let level = vitality(for: score)
        return 0.06 + 0.5 * level * level
    }
}
