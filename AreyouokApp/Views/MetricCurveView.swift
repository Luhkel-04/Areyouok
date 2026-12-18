import SwiftUI
import Charts
import AreyouokCore

struct MetricCurveView: View {
    @Environment(\.appLanguage) private var language
    let store: AssessmentStore
    let item: MetricCurveItem
    @State private var granularity: MetricCurveGranularity
    @State private var state: LoadState = .loading
    @State private var retry = 0
    @State private var selectedPoint: MetricSeriesPoint?
    @ScaledMetric(relativeTo: .subheadline) private var calloutSpace: CGFloat = 52

    private enum LoadState {
        case loading
        case loaded([MetricSeriesPoint])
        case failed(protectedData: Bool)
    }

    private struct Request: Equatable {
        let item: MetricCurveItem
        let granularity: MetricCurveGranularity
        let revision: UUID
        let bucket: Date?
        let retry: Int
    }

    init(store: AssessmentStore, item: MetricCurveItem) {
        self.store = store
        self.item = item
        _granularity = State(initialValue: item.granularities.first ?? .daily)
    }

    private var periodTitle: String {
        switch granularity {
        case .hourly: language.ui("近 24 小时")
        case .daily: language.ui("近 30 天")
        case .weekly: language.ui("近 12 周")
        case .monthly: language.ui("近 12 个月")
        }
    }

    var body: some View {
        let calendar = Calendar.current
        let starts = granularity.bucketStarts(at: store.snapshot.assessedAt, calendar: calendar)
        let request = Request(item: item, granularity: granularity, revision: store.curveRevision, bucket: starts.last, retry: retry)
        MetricsPage(store: store, title: item.title(in: language)) {
            Picker(language.ui("时间粒度"), selection: $granularity) {
                ForEach(item.granularities, id: \.self) { Text($0.title(in: language)).tag($0) }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 14) {
                Text("\(periodTitle) · \(item.unit(in: language))").font(.headline)
                switch state {
                case .loading:
                    ProgressView(language.ui("正在读取曲线…")).frame(maxWidth: .infinity, minHeight: 160)
                case .failed(let protectedData):
                    Text(protectedData ? language.ui("健康数据受保护，请解锁后重试。")
                         : store.healthStatus.message(in: language) ?? language.ui("暂时无法读取曲线，请重试。")).font(.subheadline)
                    Button(language.ui("重新读取")) { retry += 1 }.buttonStyle(.bordered)
                case .loaded(let points):
                    if points.isEmpty {
                        ContentUnavailableView(language.ui("此周期暂无样本"), systemImage: "chart.xyaxis.line")
                    } else {
                        curve(points, starts: starts)
                    }
                }
            }
            .metricCard()

            if case .loaded(let points) = state, !points.isEmpty {
                statistics(points)
            }
        }
        .task(id: request) {
            selectedPoint = nil
            state = .loading
            do {
                let points = try await store.loadCurveSeries(for: item, granularity: request.granularity)
                try Task.checkCancellation()
                state = .loaded(points)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                state = .failed(protectedData: (error as? HealthReadError) == .protectedData)
            }
        }
    }

    private struct PlottedPoint: Identifiable {
        let point: MetricSeriesPoint
        let segment: Int
        var id: Date { point.date }
    }

    private func curve(_ points: [MetricSeriesPoint], starts: [Date]) -> some View {
        let indices = Dictionary(uniqueKeysWithValues: starts.enumerated().map { ($0.element, $0.offset) })
        var segment = 0
        let plotted = points.enumerated().map { index, point in
            if index > 0 {
                let previous = points[index - 1]
                if point.metric != previous.metric || indices[point.date] != indices[previous.date].map({ $0 + 1 }) {
                    segment += 1
                }
            }
            return PlottedPoint(point: point, segment: segment)
        }
        let sources = item.metrics.filter { metric in points.contains { $0.metric == metric } }
        let baselines = sources.compactMap { metric -> (metric: Metric, center: Double)? in
            store.baseline.entry(for: metric, period: item.period).personalCenter.map { (metric, $0) }
        }
        let values = points.map(\.value) + baselines.map(\.center)
        let low = values.min() ?? 0, high = values.max() ?? 0
        let padding = max((high - low) * 0.15, max(0.1, high * 0.005))
        let domain = max(0, low - padding)...(high + padding)
        let color = OKLCHColorInterpolator.accentColor(for: Double(store.snapshot.score ?? 0))
        let accent = Color(red: color.red, green: color.green, blue: color.blue)

        return VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(plotted) { reading in
                    let point = reading.point
                    let x = PlottableValue.value(language.ui("周期"), point.date)
                    let y = PlottableValue.value(item.unit(in: language), point.value)
                    let series = PlottableValue.value(language.ui("连续时段"), reading.segment)
                    AreaMark(x: x, yStart: .value(language.ui("下界"), domain.lowerBound), yEnd: y, series: series)
                        .foregroundStyle(accent.opacity(0.15)).accessibilityHidden(true)
                    LineMark(x: x, y: y, series: series)
                        .foregroundStyle(accent).accessibilityHidden(true)
                    PointMark(x: x, y: y)
                        .symbol(point.metric == .hrvSDNN ? .diamond : .circle)
                        .symbolSize(24)
                        .foregroundStyle(accent)
                        .accessibilityLabel([item.title(in: language), point.metric?.hrvSourceName, point.date.formatted(Date.FormatStyle(date: .abbreviated, time: granularity == .hourly ? .shortened : .omitted, locale: language.locale))]
                            .compactMap { $0 }.joined(separator: language == .en ? ", " : "，"))
                        .accessibilityValue(item.formatted(point.value, in: language))
                }
                ForEach(baselines, id: \.metric) { baseline in
                    RuleMark(y: .value(language.ui("个人基线"), baseline.center))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: baseline.metric == .hrvSDNN ? [2, 3] : [6, 3]))
                        .foregroundStyle(.black.opacity(0.6))
                }
                if let selected = selectedPoint {
                    RuleMark(x: .value(language.ui("选中时间"), selected.date))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(accent.opacity(0.45))
                        .accessibilityHidden(true)
                    PointMark(x: .value(language.ui("周期"), selected.date), y: .value(item.unit(in: language), selected.value))
                        .symbol {
                            Circle()
                                .fill(accent)
                                .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                                .frame(width: 13, height: 13)
                        }
                        .annotation(position: .top, spacing: 8, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            callout(for: selected)
                        }
                }
            }
            .chartXScale(domain: (starts.first ?? points[0].date)...(starts.last ?? points[points.count - 1].date))
            .chartYScale(domain: domain)
            .chartXAxis {
                AxisMarks(values: starts.enumerated().compactMap { index, date in index % (granularity.bucketCount / 4) == 0 ? date : nil }) { tick in
                    AxisGridLine()
                    AxisTick()
                    if let date = tick.as(Date.self) {
                        AxisValueLabel {
                            switch granularity {
                            case .hourly: Text(date, format: .dateTime.hour().minute())
                            case .daily, .weekly: Text(date, format: .dateTime.month(.defaultDigits).day())
                            case .monthly: Text(date, format: .dateTime.month(.abbreviated))
                            }
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            guard let anchor = proxy.plotFrame else { return }
                            let frame = geometry[anchor]
                            let location = CGPoint(x: tap.location.x - frame.minX, y: tap.location.y - frame.minY)
                            // An endpoint's symbol can extend a few points beyond the plot.
                            let hit = frame.insetBy(dx: -6, dy: -6).contains(tap.location)
                                ? nearestPoint(to: location, in: points, proxy: proxy) : nil
                            selectedPoint = hit?.date == selectedPoint?.date ? nil : hit
                        })
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 210)
            .padding(.top, calloutSpace)
            .environment(\.colorScheme, .light)
            .sensoryFeedback(.selection, trigger: selectedPoint?.date)

            if sources.contains(.hrvRMSSD) || sources.contains(.hrvSDNN) {
                Text(sources.compactMap { $0 == .hrvRMSSD ? "● RMSSD" : "◆ SDNN" }.joined(separator: "　")).font(.caption)
            }
            ForEach(baselines, id: \.metric) { baseline in
                let name = baseline.metric.hrvSourceName.map { " · \($0)" } ?? ""
                Text(language.ui("个人基线%@　%@", name, item.formatted(baseline.center, in: language))).font(.caption)
            }
        }
    }

    private func nearestPoint(to location: CGPoint, in points: [MetricSeriesPoint], proxy: ChartProxy) -> MetricSeriesPoint? {
        var nearest: MetricSeriesPoint?
        var distanceLimit: CGFloat = 38
        for point in points {
            guard let position = proxy.position(for: (x: point.date, y: point.value)) else { continue }
            let distance = hypot(position.x - location.x, position.y - location.y)
            if distance <= distanceLimit {
                nearest = point
                distanceLimit = distance
            }
        }
        return nearest
    }

    private func callout(for point: MetricSeriesPoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(item.formatted(point.value, in: language)).font(.subheadline.bold().monospacedDigit())
                if let source = point.metric?.hrvSourceName { Text(source).font(.caption2) }
            }
            Text(periodLabel(for: point.date)).font(.caption).foregroundStyle(.black.opacity(0.72))
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(red: 1, green: 0.985, blue: 0.95), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.black.opacity(0.12)) }
        .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
        .allowsHitTesting(false)
    }

    private func periodLabel(for date: Date) -> String {
        let calendar = Calendar.current
        func monthDay(_ date: Date) -> String {
            date.formatted(.dateTime.month(.abbreviated).day().locale(language.locale))
        }
        switch granularity {
        case .hourly: return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale))
        case .daily: return monthDay(date)
        case .weekly:
            guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return monthDay(date) }
            return "\(monthDay(week.start))–\(monthDay(week.end.addingTimeInterval(-1)))"
        case .monthly:
            return date.formatted(.dateTime.year().month(.abbreviated).locale(language.locale))
        }
    }

    private func statistics(_ points: [MetricSeriesPoint]) -> some View {
        let sources: [Metric?] = item == .activeEnergy ? [nil] : item.metrics.map { Optional($0) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(language.ui("周期统计")).font(.headline)
            ForEach(sources, id: \.self) { source in
                let values = points.filter { $0.metric == source }.map(\.value)
                if let low = values.min(), let high = values.max() {
                    if let name = source?.hrvSourceName { Text(name).font(.subheadline.weight(.semibold)) }
                    LabeledContent(language.ui("均值"), value: item.formatted(values.reduce(0, +) / Double(values.count), in: language))
                    LabeledContent(language.ui("最高"), value: item.formatted(high, in: language))
                    LabeledContent(language.ui("最低"), value: item.formatted(low, in: language))
                }
            }
        }
        .font(.subheadline.monospacedDigit())
        .metricCard()
    }
}
