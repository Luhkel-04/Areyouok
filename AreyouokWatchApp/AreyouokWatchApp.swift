import SwiftUI
import AreyouokCore

@main
struct AreyouokWatchApp: App {
    var body: some Scene {
        WindowGroup {
            VStack {
                Text("数据不足").font(.headline)
                Text("等待健康样本").font(.caption)
            }
            .accessibilityHint(SafetyGuardrail.disclaimer)
        }
    }
}
