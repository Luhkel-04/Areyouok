import SwiftUI
import AreyouokCore

struct WatchDashboardView: View {
    let store: WatchAssessmentStore
    let detector: QuickCheckSession
    private enum Page: Hashable { case detection, check }
    @State private var path: [Page] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 7) {
                    if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(alert.headline).font(.headline)
                        Text(alert.actionAdvice.joined(separator: " ")).font(.caption)
                    } else {
                        ring
                        if let level = store.snapshot.level { Text(level.statusWord).font(.headline) }
                        if store.headline != "数据不足" { Text(store.headline).font(.caption) }
                        if let sampledAt = store.snapshot.evidence.filter({ $0.influence > 0 }).compactMap(\.sampledAt).max() {
                            Text("最近采样 \(sampledAt, style: .relative)前").font(.caption2)
                        }
                    }
                    NavigationLink("即时检测", value: Page.detection)
                    NavigationLink("体感自查", value: Page.check)
                    if let status = store.status { Text(status).font(.caption2) }
                    if let issue = store.storageIssue { Text(issue).font(.caption2) }
                    if !store.requestedAccess || store.status != nil {
                        Button("连接苹果健康") { Task { await store.requestAccess() } }
                            .disabled(store.requestingAccess)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 5)
            }
            .foregroundStyle(tone.prefersDarkText ? Color.black : Color.white)
            .background { background.ignoresSafeArea() }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .detection: QuickCheckView(session: detector, store: store)
                case .check: WatchSelfCheckView(store: store)
                }
            }
        }
        .onChange(of: store.snapshot.feeling) { _, feeling in
            if feeling == .unwell {
                detector.cancel()
                path.removeAll()
            }
        }
    }

    private var tone: SRGBColor { OKLCHColorInterpolator.color(for: Double(store.snapshot.score ?? 75)) }
    private var base: Color { store.snapshot.score == nil ? Color(white: 0.9) : Color(tone) }
    @ViewBuilder private var background: some View {
        if #available(watchOS 11, *) {
            MeshGradient(width: 2, height: 2, points: [[0, 0], [1, 0], [0, 1], [1, 1]],
                         colors: [base, Color(white: 0.95), base, base])
        } else {
            LinearGradient(colors: [Color(white: 0.95), base], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var ring: some View {
        let score = store.snapshot.score
        return ZStack {
            Circle().stroke(Color.black.opacity(0.12), lineWidth: 6)
            if let score {
                Circle().trim(from: 0, to: Double(score) / 100)
                    .stroke(Color(OKLCHColorInterpolator.accentColor(for: Double(score))), lineWidth: 6)
                    .rotationEffect(.degrees(-90))
                Text("\(score)").font(.system(size: 38, weight: .semibold, design: .rounded))
            } else { Text("数据不足").font(.caption) }
        }
        .frame(width: 84, height: 84)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.map { "活力 \($0) 分" } ?? "数据不足")
    }
}

private extension Color {
    init(_ rgb: SRGBColor) { self.init(red: rgb.red, green: rgb.green, blue: rgb.blue) }
}
