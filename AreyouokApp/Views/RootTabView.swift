import SwiftUI
import AreyouokCore

extension EnvironmentValues {
    @Entry var isDockHidden: Binding<Bool> = .constant(false)
}

struct RootTabView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    @State private var selectedTab: Page = .today
    @State private var hiddenDockPages: Set<Page> = []
    private var isDockHidden: Bool { hiddenDockPages.contains(selectedTab) }
    @GestureState private var dragX: CGFloat?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let dockHeight: CGFloat = 56
    private static let buttonWidth: CGFloat = 52
    private static let spacing: CGFloat = 4
    private static let dockPadding: CGFloat = 5
    private static let snap = Animation.spring(response: 0.30, dampingFraction: 0.78)

    private enum Page: CaseIterable, Hashable {
        case today, metrics, advisor, history, settings

        func title(in language: AppLanguage) -> String {
            switch self {
            case .today: language.ui("今日")
            case .metrics: language.ui("数据")
            case .advisor: language.ui("收纳盒")
            case .history: language.ui("趋势")
            case .settings: language.ui("设置")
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
        selectedTab = page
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
        let pages = layoutDirection == .leftToRight ? Page.allCases : Array(Page.allCases.reversed())
        let stride = Self.buttonWidth + Self.spacing
        let firstCenter = Self.dockPadding + Self.buttonWidth / 2
        let lastCenter = firstCenter + CGFloat(pages.count - 1) * stride
        let selectedIndex = pages.firstIndex(of: selectedTab) ?? 0
        let selectedCenter = firstCenter + CGFloat(selectedIndex) * stride
        let selectedX = reduceMotion ? selectedCenter : dragX ?? selectedCenter

        return HStack(spacing: Self.spacing) {
            ForEach(Page.allCases, id: \.self) { page in
                dockButton(for: page)
            }
        }
        .padding(Self.dockPadding)
        .background(alignment: .center) {
            dockSlider
                .offset(x: selectedX - (firstCenter + lastCenter) / 2)
                .animation(reduceMotion || dragX != nil ? nil : Self.snap, value: selectedTab)
                .animation(reduceMotion || dragX != nil ? nil : Self.snap, value: dragX == nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule().fill(.linearGradient(colors: [.white.opacity(0.30), .white.opacity(0.03)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay {
                    Capsule()
                        .strokeBorder(.linearGradient(stops: [.init(color: .white.opacity(0.88), location: 0),
                                                              .init(color: .white.opacity(0.18), location: 0.55),
                                                              .init(color: .primary.opacity(0.17), location: 1)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.13), radius: 12, y: 5)
                .allowsHitTesting(false)
        }
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .updating($dragX) { value, x, transaction in
                    transaction.animation = nil
                    x = min(lastCenter, max(firstCenter, value.location.x))
                }
                .onChanged { selectDockPage(at: $0.location.x, firstCenter: firstCenter, stride: stride, pages: pages) }
                .onEnded { selectDockPage(at: $0.location.x, firstCenter: firstCenter, stride: stride, pages: pages) }
        )
    }

    private var dockSlider: some View {
        Capsule()
            .fill(.thinMaterial)
            .overlay {
                Capsule().fill(.linearGradient(colors: [.white.opacity(0.55), Color.mint.opacity(0.12), .white.opacity(0.10)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                Capsule().strokeBorder(.linearGradient(colors: [.white.opacity(0.95), .white.opacity(0.18), .primary.opacity(0.20)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
            .frame(width: Self.buttonWidth, height: Self.dockHeight - 10)
            .scaleEffect(x: !reduceMotion && dragX != nil ? 1.10 : 1, y: !reduceMotion && dragX != nil ? 0.96 : 1)
    }

    private func selectDockPage(at x: CGFloat, firstCenter: CGFloat, stride: CGFloat, pages: [Page]) {
        let index = min(pages.count - 1, max(0, Int(((x - firstCenter) / stride).rounded())))
        let page = pages[index]
        if page != selectedTab { select(page) }
    }

    private func dockButton(for page: Page) -> some View {
        let isSelected = selectedTab == page
        let selectedInk = colorScheme == .dark ? Color.white : Color(red: 0.13, green: 0.25, blue: 0.20)
        return Button {
            select(page)
        } label: {
            Image(systemName: page.symbol(selected: isSelected))
                .font(.system(size: 20, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? selectedInk : .primary)
                .frame(width: Self.buttonWidth, height: Self.dockHeight - 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(page.title(in: language)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
