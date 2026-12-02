import SwiftUI
import AreyouokCore

struct QuickCheckView: View {
    let session: QuickCheckSession
    let store: WatchAssessmentStore
    @State private var seconds = 30
    @State private var result: QuickCheckSummary?
    @State private var resultScore: Int?
    @State private var breathingStart = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                WatchSafetyAlertCard(advice: alert)
            } else if session.lifecycle.id != nil {
                monitoring
            } else if let result {
                completion(result)
            } else {
                standby
            }
        }
        .padding(.horizontal, 8)
        .watchNavigationBackground(score: store.snapshot.score)
        .navigationTitle("即时检测")
        .onChange(of: session.lifecycle.phase) { _, phase in
            if phase == .running { breathingStart = Date() }
        }
        .onDisappear { session.cancel() }
    }

    private var standby: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach([30, 60], id: \.self) { duration in
                        Button { seconds = duration } label: {
                            Text("\(duration) 秒")
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .foregroundStyle(seconds == duration ? .white : .black)
                                .background(seconds == duration ? Color(white: 0.2) : .white.opacity(0.5), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(seconds == duration ? .isSelected : [])
                    }
                }
                Text("戴紧手表，坐稳并放松手腕。").font(.caption)
                Button("开始检测") {
                    Task {
                        await session.start(seconds: seconds) { summary in
                            store.complete(summary)
                            resultScore = store.snapshot.score
                            result = summary
                        }
                    }
                }.buttonStyle(WatchPrimaryButtonStyle())
                if let message = session.message { Text(message).font(.caption2) }
            }
        }
        .multilineTextAlignment(.center)
    }

    private var monitoring: some View {
        GeometryReader { geometry in
            let diameter = max(0, min(geometry.size.width * 0.74, geometry.size.height - 62))
            let bpm = session.bpm.map { Int($0.rounded()) }
            VStack(spacing: 5) {
                TimelineView(.animation(minimumInterval: 1 / 15, paused: reduceMotion)) { tick in
                    let elapsed = reduceMotion ? Double(seconds - session.remaining) : tick.date.timeIntervalSince(breathingStart)
                    let angle = elapsed * .pi / 4
                    let progress = Double(max(0, min(seconds, session.remaining))) / Double(seconds)
                    ZStack {
                        Circle().strokeBorder(.black.opacity(0.12), lineWidth: 5)
                        if progress > 0 {
                            Circle().inset(by: 2.5).trim(from: 0, to: progress)
                                .stroke(WatchAppearance.accent(store.snapshot.score ?? 75),
                                        style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Circle().fill(.white.opacity(0.47))
                            .scaleEffect(reduceMotion ? 0.75 : 0.75 - 0.12 * cos(angle))
                        Text(bpm.map { "\($0)" } ?? "—")
                            .font(.system(size: diameter * 0.49, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: diameter * 0.86)
                            .accessibilityLabel(bpm.map { "心率 \($0) BPM" } ?? "等待心率")
                    }
                    .accessibilityElement(children: .combine)
                }
                .frame(width: diameter, height: diameter)
                Text("\(breathingPrompt) · BPM · \(session.remaining, format: .number.precision(.integerLength(2))) 秒")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("\(breathingPrompt)，剩余 \(session.remaining) 秒")
                Button("取消检测") { session.cancel() }.buttonStyle(WatchPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var breathingPrompt: String {
        switch session.lifecycle.phase {
        case .preparing: "准备中"
        case .finishing: "正在计算"
        default: (seconds - session.remaining) % 8 < 4 ? "吸气" : "呼气"
        }
    }

    private func completion(_ summary: QuickCheckSummary) -> some View {
        ScrollView {
            VStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("检测结果").font(.headline)
                    Text("均值 \(Int(summary.meanBPM.rounded())) · 峰值 \(Int(summary.peakBPM.rounded())) BPM")
                    Text("心率变化 \(summary.changeBPM.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))) BPM")
                    Text(resultScore.map { "活力 \($0) 分" } ?? "活力数据不足").fontWeight(.semibold)
                }
                .font(.caption2)
                .watchCard()
                if let issue = store.storageIssue { Text(issue).font(.caption2) }
                Button("再测一次") { result = nil }.buttonStyle(WatchPrimaryButtonStyle())
            }
        }
    }
}
