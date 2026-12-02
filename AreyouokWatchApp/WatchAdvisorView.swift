import SwiftUI
import AreyouokCore

struct WatchAdvisorView: View {
    let store: WatchAssessmentStore
    let openCheck: () -> Void
    let openDetection: () -> Void
    let openAdvice: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(compact: false, showsTitle: true)
            content(compact: true, showsTitle: true)
            content(compact: true)
            ScrollView { content(compact: true) }
        }
        .padding(.horizontal, 10)
    }

    private func content(compact: Bool, showsTitle: Bool = false) -> some View {
        VStack(spacing: 9) {
            VStack(spacing: compact ? 2 : 6) {
                if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                    WatchSafetyAlertCard(advice: alert)
                } else {
                    if showsTitle { Text("建议与自查").font(compact ? .footnote.weight(.semibold) : .headline) }
                    Button(action: openAdvice) {
                        VStack(alignment: .leading, spacing: 2) {
                            let local = LocalAdvisor.advice(for: store.snapshot)
                            HStack(spacing: 4) {
                                Text(store.phoneAdvice?.headline ?? local.headline)
                                    .font(.footnote.bold())
                                    .lineLimit(compact ? 1 : 2)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                            }
                            if !compact {
                                Text(store.phoneAdvice?.summary ?? local.summary).font(.caption2).lineLimit(2)
                            }
                        }
                        .watchCard()
                    }.buttonStyle(.plain)
                    let sample = store.snapshot.evidence.filter { $0.influence > 0 }.compactMap(\.sampledAt).max()
                    if compact, let sample, store.snapshot.suggestsBreathingCheck {
                        Text("采样 \(sample, style: .time) · 呼吸补采 HRV")
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityHint("可用「正念 → 呼吸」补采")
                    } else {
                        if let sample { Text("采样 \(sample, style: .time)").font(.caption2) }
                        if store.snapshot.suggestsBreathingCheck {
                            Text("HRV 可用「正念 → 呼吸」补采").font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                }
            }
            VStack(spacing: 12) {
                Button("我现在怎么样？", action: openCheck).buttonStyle(WatchPrimaryButtonStyle())
                if store.snapshot.feeling != .unwell {
                    Button("即时检测 · 30／60 秒", action: openDetection).buttonStyle(WatchPrimaryButtonStyle())
                }
            }
        }
    }
}

struct WatchAdviceDetail: View {
    let store: WatchAssessmentStore

    var body: some View {
        ScrollView {
            if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                WatchSafetyAlertCard(advice: alert)
            } else {
                let local = LocalAdvisor.advice(for: store.snapshot)
                let phone = store.phoneAdvice
                VStack(alignment: .leading, spacing: 7) {
                    Text(phone?.headline ?? local.headline).font(.headline)
                    Text(phone?.summary ?? local.summary)
                    if let insight = phone?.mismatchInsight, !insight.isEmpty { Text(insight) }
                    ForEach(Array((phone?.actionAdvice ?? local.actionAdvice).enumerated()), id: \.offset) { _, action in
                        Label(action, systemImage: "checkmark.circle")
                    }
                    Text(phone?.dataConfidenceNote ?? local.dataConfidenceNote).font(.caption2)
                }
                .font(.footnote)
                .watchCard()
            }
        }
        .padding(.horizontal, 8)
        .watchNavigationBackground(score: store.snapshot.score)
        .navigationTitle("建议")
    }
}
