import SwiftUI
import AreyouokCore

struct MetricsNavigationView: View {
    let store: AssessmentStore
    @State private var path = NavigationPath()
    @Environment(\.isDockHidden) private var isDockHidden

    var body: some View {
        NavigationStack(path: $path) {
            MetricsOverviewView(store: store)
                .navigationDestination(for: AreyouokCore.Dimension.self) { MetricDimensionView(store: store, dimension: $0) }
                .navigationDestination(for: MetricCurveItem.self) { MetricCurveView(store: store, item: $0) }
        }
        .onChange(of: path.count, initial: true) { _, depth in isDockHidden.wrappedValue = depth > 0 }
    }
}

struct MetricsPage<Content: View>: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        let palette = OKLCHColorInterpolator.color(for: Double(store.snapshot.score ?? 0))
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let alert = SafetyGuardrail.alert(for: store.snapshot.feeling, language: language) {
                    SafetyAlertView(advice: alert)
                }
                if let profile = store.mockProfile {
                    Label(language.ui("模拟数据 · %@", profile.title(in: language)), systemImage: "testtube.2").font(.footnote.weight(.semibold))
                }
                content()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background { VitalityBackground(palette: palette).ignoresSafeArea() }
        .foregroundStyle(palette.prefersDarkText ? Color.black : .white)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }
}

private extension AreyouokCore.Dimension {
    var symbol: String {
        switch self {
        case .nightVitals: "waveform.path.ecg"
        case .sleep: "bed.double"
        case .daytime: "sun.max"
        }
    }

    var summaryItems: [MetricCurveItem] {
        switch self {
        case .nightVitals: [.nightHRV, .nightHeartRate]
        case .sleep: [.sleepMinutes, .awakeMinutes]
        case .daytime: [.daytimeHeartRate, .activeEnergy]
        }
    }
}

extension MetricCurveItem {
    func formatted(_ value: Double, in language: AppLanguage) -> String {
        "\(value.formatted(.number.locale(language.locale).precision(.fractionLength(0...2)))) \(unit(in: language))"
    }

    @MainActor fileprivate func evidence(in store: AssessmentStore) -> MetricEvidence? {
        for metric in metrics {
            if let found = store.snapshot.evidence.first(where: { $0.dimension == dimension && $0.metric == metric && $0.value != nil }) {
                return found
            }
        }
        return nil
    }

    @MainActor fileprivate func reading(in store: AssessmentStore) -> String {
        let value = self == .activeEnergy ? store.todayActiveEnergy : evidence(in: store)?.value
        let language = store.language
        return value.map { formatted($0, in: language) } ?? language.ui("暂无样本")
    }
}

extension Metric {
    var hrvSourceName: String? {
        switch self {
        case .hrvRMSSD: "RMSSD"
        case .hrvSDNN: "SDNN"
        default: nil
        }
    }
}

struct MetricsOverviewView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    private let dimensions: [AreyouokCore.Dimension] = [.nightVitals, .sleep, .daytime]

    var body: some View {
        MetricsPage(store: store, title: language.ui("数据")) {
            ForEach(dimensions, id: \.self) { dimension in
                NavigationLink(value: dimension) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(dimension.title(in: language), systemImage: dimension.symbol).font(.headline)
                            Spacer()
                            if let score = store.snapshot.presentationValue(for: dimension) {
                                Text(language.ui("%@ 分", Int(score.rounded()))).monospacedDigit()
                            } else {
                                Text(language.ui("依据不足")).font(.footnote)
                            }
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        ForEach(dimension.summaryItems, id: \.self) { item in
                            HStack {
                                Text(item.title(in: language))
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(item.reading(in: store)).monospacedDigit()
                                    if let evidence = item.evidence(in: store), evidence.freshness == .stale,
                                       let date = evidence.sampledAt {
                                        Text(language.ui("较早 · %@", date.formatted(.relative(presentation: .named).locale(language.locale)))).font(.caption)
                                    }
                                }
                            }
                            .font(.subheadline)
                        }
                    }
                    .metricCard()
                }
                .buttonStyle(.plain)
            }
        }
        .refreshable { await store.refreshForeground() }
    }
}

private struct MetricDimensionView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    let dimension: AreyouokCore.Dimension

    var body: some View {
        let palette = OKLCHColorInterpolator.color(for: Double(store.snapshot.score ?? 0))
        let ink: Color = palette.prefersDarkText ? .black : .white
        MetricsPage(store: store, title: dimension.title(in: language)) {
            ForEach(MetricCurveItem.allCases.filter { $0.dimension == dimension }, id: \.self) { item in
                NavigationLink(value: item) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(item.title(in: language)).font(.title3.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(ink.opacity(0.13))
                        .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.08)).frame(height: 1) }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.reading(in: store))
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(ink)
                            details(for: item)
                        }
                        .font(.footnote)
                        .foregroundStyle(ink.opacity(0.75))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ink.opacity(0.06))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func details(for item: MetricCurveItem) -> some View {
        if item == .activeEnergy {
            if let date = store.lastReadAt {
                Text(language.ui("今日累计 · %@ 更新", date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale))))
            } else {
                Text(language.ui("今日累计 · 动态能量"))
            }
            Text(language.ui("暂无个人基线"))
        } else {
            let evidence = item.evidence(in: store)
            if let evidence, let date = evidence.sampledAt {
                let source = evidence.source == .quickCheck ? language.ui("即时检测") : evidence.metric.hrvSourceName
                Text([source, evidence.freshness.title(in: language), date.formatted(.relative(presentation: .named).locale(language.locale))]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if let metric = evidence?.metric ?? item.metrics.first {
                let entry = evidence?.baseline ?? store.baseline.entry(for: metric, period: item.period)
                if let center = entry.personalCenter {
                    Text(language.ui("个人基线 %@ · %@ 天", item.formatted(center, in: language), entry.days))
                } else {
                    Text(language.ui("个人基线建立中"))
                }
            }
        }
    }
}

extension View {
    func metricCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
    }
}
