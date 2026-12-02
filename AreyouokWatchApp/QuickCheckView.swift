import SwiftUI
import AreyouokCore

struct QuickCheckView: View {
    let session: QuickCheckSession
    let store: WatchAssessmentStore
    @State private var seconds = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                    Text(alert.headline).font(.headline)
                    Text(alert.actionAdvice.joined(separator: " ")).font(.caption)
                }
                if session.lifecycle.id != nil {
                    TimelineView(.animation(minimumInterval: 1 / 15, paused: reduceMotion)) { tick in
                        let angle = tick.date.timeIntervalSinceReferenceDate * .pi / 4
                        let inhale = sin(angle) >= 0
                        ZStack {
                            Circle().fill(Color.mint.opacity(0.3))
                                .scaleEffect(reduceMotion ? 1 : 0.82 - 0.18 * cos(angle))
                            Text(session.lifecycle.phase == .preparing ? "准备中" : inhale ? "吸气" : "呼气")
                        }
                    }
                    .frame(height: 55)
                    Text("剩余 \(session.remaining) 秒").monospacedDigit()
                    Text(session.bpm.map { "\(Int($0.rounded())) 次／分" } ?? "等待心率").font(.caption)
                    Button("取消检测") { session.cancel() }
                } else {
                    Picker("检测时长", selection: $seconds) {
                        Text("30 秒").tag(30)
                        Text("60 秒").tag(60)
                    }
                    Button("开始检测") {
                        Task { await session.start(seconds: seconds, onResult: store.complete) }
                    }
                    if let message = session.message { Text(message).font(.caption) }
                }
            }.multilineTextAlignment(.center)
        }
        .navigationTitle("即时检测")
        .onDisappear { session.cancel() }
    }
}
