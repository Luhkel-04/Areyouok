import SwiftUI
import AreyouokCore

struct WatchDashboardView: View {
    let store: WatchAssessmentStore
    let openCheck: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 175
            let showsHealthButton = !store.requestedAccess || store.status != nil
            let reservedHeight: CGFloat = (store.snapshot.level == nil ? 42 : 55) + (showsHealthButton ? 17 : 0)
            let diameter = max(0, min(geometry.size.width * 0.63, geometry.size.height * 0.63,
                                      geometry.size.height - reservedHeight))
            VStack(spacing: compact ? 4 : 6) {
                if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                    WatchSafetyAlertCard(advice: alert)
                    Button("体感自查", action: openCheck).buttonStyle(WatchPrimaryButtonStyle())
                } else {
                    ring(diameter: diameter)
                    if let level = store.snapshot.level {
                        Text(level.statusWord).font(.footnote.weight(.semibold))
                    }
                    dimensions(compact: compact)
                    if showsHealthButton {
                        Button("连接苹果健康") { Task { await store.requestAccess() } }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.semibold))
                            .disabled(store.requestingAccess)
                            .accessibilityHint(store.status ?? "")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 10)
        }
    }

    private func ring(diameter: CGFloat) -> some View {
        let score = store.snapshot.score
        let line: CGFloat = diameter < 110 ? 10 : 12
        return ZStack {
            Circle().strokeBorder(.black.opacity(0.12), lineWidth: line)
            if let score {
                if score > 0 {
                    Circle().inset(by: line / 2).trim(from: 0, to: Double(score) / 100)
                        .stroke(WatchAppearance.accent(score), style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Text(score, format: .number)
                    .font(.system(size: diameter * 0.49, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            } else { Text("数据不足").font(.caption.weight(.semibold)) }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.map { "活力 \($0) 分" } ?? "数据不足")
    }

    private func dimensions(compact: Bool) -> some View {
        HStack(spacing: 4) {
            dimension("夜间", .nightVitals, compact: compact)
            dimension("睡眠", .sleep, compact: compact)
            dimension("日内", .daytime, compact: compact)
        }
        .padding(4)
        .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 10))
    }

    private func dimension(_ label: String, _ key: AreyouokCore.Dimension, compact: Bool) -> some View {
        let value = store.snapshot.subscores[key].map { Int($0.rounded()) }
        let weight = store.snapshot.effectiveWeights[key, default: 0]
        let score = Text(value.map { "\($0)" } ?? "—").font(.caption.weight(.semibold)).monospacedDigit()
        let percent = Text(weight, format: .percent.precision(.fractionLength(0))).font(.system(size: 10))
        return VStack(spacing: 0) {
            Text(label).font(.system(size: 11))
            if compact {
                HStack(spacing: 2) {
                    score
                    if value != nil { percent }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            } else {
                score
                if value != nil { percent }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
