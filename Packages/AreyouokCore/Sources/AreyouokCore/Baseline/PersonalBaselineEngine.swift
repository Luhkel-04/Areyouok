import Foundation

extension Metric {
    // Engineering defaults for sparse history. Temperature always needs personal history.
    var reference: (center: Double, scale: Double) {
        switch self {
        case .sleepMinutes: return (450, 60)
        case .awakeMinutes: return (25, 15)
        case .restingHeartRate: return (65, 8)
        case .respiratoryRate: return (16, 2)
        case .oxygenPercent: return (97, 1.5)
        case .wristTemperature: return (0, 0.25)
        case .heartRate: return (75, 15)
        case .hrvSDNN: return (45, 15)
        }
    }
}

/// HR and HRV have distinct night/day histories. Each other metric has one series.
fileprivate struct BaselineSeries: Hashable, Sendable {
    let metric: Metric
    let isNight: Bool

    init(_ metric: Metric, _ period: SamplePeriod = .daytime) {
        self.metric = metric
        isNight = (metric == .heartRate || metric == .hrvSDNN) && period == .night
    }
}

public struct PersonalBaseline: Sendable {
    public struct Entry: Sendable {
        public let center: Double?
        public let scale: Double
        public let days: Int
        public var isBuilding: Bool { days < 5 }
        public var progressNote: String? {
            isBuilding ? "个人基线建立中（已收集 \(days)/14 天）" : nil
        }
    }

    fileprivate let entries: [BaselineSeries: Entry]

    public func entry(for metric: Metric, period: SamplePeriod = .daytime) -> Entry {
        // The builder prepopulates every supported series, including empty histories.
        entries[BaselineSeries(metric, period)]!
    }

    public func deviation(for metric: Metric, value: Double, period: SamplePeriod = .daytime) -> Double? {
        let entry = entry(for: metric, period: period)
        guard let center = entry.center, metric.accepts(value) else { return nil }
        return (value - center) / entry.scale
    }
}

public struct PersonalBaselineEngine {
    public let windowDays: Int

    public init(windowDays: Int = 14) {
        self.windowDays = min(30, max(14, windowDays))
    }

    public func build(history: [MetricSample], at now: Date, calendar: Calendar) -> PersonalBaseline {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -windowDays, to: today) ?? today
        var groups: [BaselineSeries: [Date: [Double]]] = [:]
        for sample in history where sample.sampledAt >= start && sample.sampledAt < today
            && sample.metric.accepts(sample.value) {
            let day = calendar.startOfDay(for: sample.sampledAt)
            groups[BaselineSeries(sample.metric, sample.period), default: [:]][day, default: []].append(sample.value)
        }
        var entries: [BaselineSeries: PersonalBaseline.Entry] = [:]
        let series = Metric.allCases.map { BaselineSeries($0) } + [BaselineSeries(.heartRate, .night), BaselineSeries(.hrvSDNN, .night)]
        for key in series {
            let metric = key.metric
            let daily = (groups[key] ?? [:]).values.map { median($0.sorted()) }.sorted()
            let reference = metric.reference
            let share = min(1, Double(daily.count) / 5)
            var center: Double? = metric == .wristTemperature ? nil : reference.center
            var scale = reference.scale
            if !daily.isEmpty {
                let middle = median(daily)
                let mad = median(daily.map { abs($0 - middle) }.sorted())
                let personalScale = max(reference.scale / 2, mad * 1.4826)
                if metric == .wristTemperature {
                    center = middle
                } else {
                    center = reference.center + share * (middle - reference.center)
                }
                scale += share * (personalScale - scale)
            }
            entries[key] = .init(center: center, scale: scale, days: daily.count)
        }
        return PersonalBaseline(entries: entries)
    }

    private func median(_ sorted: [Double]) -> Double {
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
