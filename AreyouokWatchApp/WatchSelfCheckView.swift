import SwiftUI
import WatchKit
import AreyouokCore

struct WatchSelfCheckView: View {
    let store: WatchAssessmentStore
    @Environment(\.dismiss) private var dismiss
    @State private var feeling = Feeling.normal
    @State private var context = ActivityContext.rest
    private let feelings: [Feeling] = [.great, .normal, .tired, .unwell]
    private let contexts: [ActivityContext] = [.work, .fitness, .outdoors, .rest, .other]

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if let alert = SafetyGuardrail.alert(for: feeling) {
                        WatchSafetyAlertCard(advice: alert).id(Feeling.unwell)
                    }
                    Text("现在的感觉").font(.caption.bold())
                    ForEach(feelings, id: \.self) { choice in
                        option(choice.watchLabel, icon: feelingIcon(choice), selected: choice == feeling) {
                            feeling = choice
                        }
                    }
                    Text("正在做什么").font(.caption.bold()).padding(.top, 3)
                    ForEach(contexts, id: \.self) { choice in
                        option(choice.watchLabel, icon: contextIcon(choice), selected: choice == context) {
                            context = choice
                        }
                    }
                    Button("确认体感") {
                        if store.submit(context: context, feeling: feeling) {
                            WKInterfaceDevice.current().play(.success)
                            dismiss()
                        }
                    }.buttonStyle(WatchPrimaryButtonStyle())
                    if let issue = store.storageIssue { Text(issue).font(.caption2) }
                }
                .padding(.horizontal, 8)
            }
            .onChange(of: feeling) { _, chosen in
                if chosen == .unwell { scroll.scrollTo(Feeling.unwell, anchor: .top) }
            }
        }
        .watchNavigationBackground(score: store.snapshot.score)
        .navigationTitle("体感自查")
        .onAppear {
            if store.snapshot.feeling != .unreported { feeling = store.snapshot.feeling }
            context = store.snapshot.context
        }
    }

    private func option(_ label: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(label, systemImage: icon)
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
            .font(.footnote)
            .padding(7)
            .background(.white.opacity(selected ? 0.75 : 0.38), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func feelingIcon(_ feeling: Feeling) -> String {
        switch feeling {
        case .great: "sparkles"
        case .normal, .unreported: "face.smiling"
        case .tired: "zzz"
        case .unwell: "exclamationmark.triangle"
        }
    }

    private func contextIcon(_ context: ActivityContext) -> String {
        switch context {
        case .work: "briefcase"
        case .fitness: "figure.strengthtraining.traditional"
        case .outdoors: "leaf"
        case .rest: "moon"
        case .other: "ellipsis.circle"
        }
    }
}
