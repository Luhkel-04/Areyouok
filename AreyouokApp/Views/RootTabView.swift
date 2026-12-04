import SwiftUI

extension EnvironmentValues {
    @Entry var isDockHidden: Binding<Bool> = .constant(false)
}

struct RootTabView: View {
    let store: AssessmentStore
    @State private var selectedTab: Page = .today
    @State private var hiddenDockPages: Set<Page> = []
    private var isDockHidden: Bool { hiddenDockPages.contains(selectedTab) }
    @Namespace private var dockSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let dockHeight: CGFloat = 56

    private enum Page: CaseIterable, Hashable {
        case today, metrics, advisor, history, settings

        var title: String {
            switch self {
            case .today: "今日"
            case .metrics: "数据"
            case .advisor: "收纳盒"
            case .history: "趋势"
            case .settings: "设置"
            }
        }

        func symbol(selected: Bool) -> String {
            switch self {
            case .today: selected ? "sun.max.fill" : "sun.max"
            case .metrics: "chart.xyaxis.line"
            case .advisor: selected ? "tray.full.fill" : "tray.full"
            case .history: "waveform.path.ecg"
            case .settings: "slider.horizontal.3"
            }
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            page(.today) { DashboardView(store: store, openSettings: { select(.settings) }) }
            MetricsNavigationView(store: store)
                .environment(\.isDockHidden, dockVisibility(for: .metrics))
                .tag(Page.metrics)
            AdvisorView(store: store)
                .environment(\.isDockHidden, dockVisibility(for: .advisor))
                .tag(Page.advisor)
            page(.history) { HistoryView(store: store) }
            page(.settings) { SettingsView(store: store) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isDockHidden {
                dock
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isDockHidden)
        .sensoryFeedback(.selection, trigger: selectedTab)
    }

    private func select(_ page: Page) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            selectedTab = page
        }
    }

    private func page<Content: View>(_ page: Page, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                // Give scroll views room to bring their last row above the floating dock.
                .contentMargins(.bottom, isDockHidden ? 0 : Self.dockHeight, for: .scrollContent)
                .toolbar(.hidden, for: .tabBar)
        }
        .environment(\.isDockHidden, dockVisibility(for: page))
        .tag(page)
    }

    private func dockVisibility(for page: Page) -> Binding<Bool> {
        Binding(get: { hiddenDockPages.contains(page) }, set: { hidden in
            if hidden { hiddenDockPages.insert(page) } else { hiddenDockPages.remove(page) }
        })
    }

    private var dock: some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases, id: \.self) { page in
                dockButton(for: page)
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(.primary.opacity(0.10), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private func dockButton(for page: Page) -> some View {
        let isSelected = selectedTab == page
        return Button {
            select(page)
        } label: {
            Image(systemName: page.symbol(selected: isSelected))
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .symbolEffect(.bounce, value: selectedTab)
                .symbolEffectsRemoved(reduceMotion || !isSelected)
                .frame(width: 52, height: Self.dockHeight - 10)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color(red: 0.12, green: 0.20, blue: 0.17))
                            .matchedGeometryEffect(id: "selection", in: dockSelection)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(page.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
