import Foundation

public enum MetricCurveGranularity: String, CaseIterable, Sendable {
    case hourly, daily, weekly, monthly

    public var title: String { title(in: .zhHans) }

    public func title(in language: AppLanguage) -> String {
        switch self {
        case .hourly: language.text("每小时")
        case .daily: language.text("每日")
        case .weekly: language.text("每周")
        case .monthly: language.text("每月")
        }
    }

    public var component: Calendar.Component {
        switch self {
        case .hourly: .hour
        case .daily: .day
        case .weekly: .weekOfYear
        case .monthly: .month
        }
    }

    public var bucketCount: Int {
        switch self {
        case .hourly: 24
        case .daily: 30
        case .weekly, .monthly: 12
        }
    }

    /// Include the current, potentially incomplete calendar bucket.
    public func bucketStarts(at now: Date, calendar: Calendar) -> [Date] {
        var starts: [Date] = []
        var cursor = now
        for _ in 0..<bucketCount {
            guard let start = calendar.dateInterval(of: component, for: cursor)?.start else { break }
            starts.append(start)
            // The preceding day may start at a different wall-clock hour after a midnight DST change.
            cursor = start.addingTimeInterval(-1)
        }
        return starts.reversed()
    }
}

public enum MetricCurveItem: String, CaseIterable, Sendable {
    case nightHRV, nightHeartRate, restingHeartRate, respiratoryRate, wristTemperature, oxygenPercent
    case sleepMinutes, awakeMinutes
    case daytimeHeartRate, daytimeHRV, activeEnergy

    public var dimension: Dimension {
        switch self {
        case .nightHRV, .nightHeartRate, .restingHeartRate, .respiratoryRate, .wristTemperature, .oxygenPercent: .nightVitals
        case .sleepMinutes, .awakeMinutes: .sleep
        case .daytimeHeartRate, .daytimeHRV, .activeEnergy: .daytime
        }
    }

    public var title: String { title(in: .zhHans) }

    public func title(in language: AppLanguage) -> String {
        switch self {
        case .nightHRV: language.text("夜间 HRV")
        case .nightHeartRate: language.text("夜间心率")
        case .restingHeartRate: language.text("日级静息心率")
        case .respiratoryRate: language.text("夜间呼吸频率")
        case .wristTemperature: language.text("睡眠手腕温度")
        case .oxygenPercent: language.text("夜间血氧饱和度")
        case .sleepMinutes: language.text("睡眠时长")
        case .awakeMinutes: language.text("入睡后觉醒时长")
        case .daytimeHeartRate: language.text("日内心率")
        case .daytimeHRV: language.text("日内 HRV")
        case .activeEnergy: language.text("活动消耗")
        }
    }

    public var unit: String { unit(in: .zhHans) }

    public func unit(in language: AppLanguage) -> String {
        switch self {
        case .nightHRV, .daytimeHRV: language.text("毫秒")
        case .nightHeartRate, .restingHeartRate, .daytimeHeartRate, .respiratoryRate: language.text("次/分钟")
        case .oxygenPercent: "%"
        case .wristTemperature: "°C"
        case .sleepMinutes, .awakeMinutes: language.text("分钟")
        case .activeEnergy: "kcal"
        }
    }

    public var granularities: [MetricCurveGranularity] {
        switch self {
        case .restingHeartRate, .wristTemperature, .sleepMinutes, .awakeMinutes: [.daily, .weekly, .monthly]
        default: MetricCurveGranularity.allCases
        }
    }

    /// Ordered by preference. Active energy is read as cumulative statistics.
    public var metrics: [Metric] {
        switch self {
        case .nightHRV, .daytimeHRV: [.hrvRMSSD, .hrvSDNN]
        case .nightHeartRate, .daytimeHeartRate: [.heartRate]
        case .restingHeartRate: [.restingHeartRate]
        case .respiratoryRate: [.respiratoryRate]
        case .wristTemperature: [.wristTemperature]
        case .oxygenPercent: [.oxygenPercent]
        case .sleepMinutes: [.sleepMinutes]
        case .awakeMinutes: [.awakeMinutes]
        case .activeEnergy: []
        }
    }

    public var period: SamplePeriod {
        dimension == .daytime || self == .restingHeartRate ? .daytime : .night
    }
}

public struct MetricSeriesPoint: Identifiable, Equatable, Sendable {
    public var id: Date { date }
    public let date: Date
    public let value: Double
    public let metric: Metric?

    public init(date: Date, value: Double, metric: Metric? = nil) {
        self.date = date
        self.value = value
        self.metric = metric
    }
}

public struct MetricSeriesAggregator: Sendable {
    public let item: MetricCurveItem
    public let granularity: MetricCurveGranularity
    public let now: Date
    public let calendar: Calendar
    public let bucketStarts: [Date]

    public init(for item: MetricCurveItem, granularity: MetricCurveGranularity, at now: Date, calendar: Calendar) {
        self.item = item
        self.granularity = granularity
        self.now = now
        self.calendar = calendar
        self.bucketStarts = item.granularities.contains(granularity) ? granularity.bucketStarts(at: now, calendar: calendar) : []
    }

    /// Reduce a bounded batch to occupied hours or reference days before releasing the raw readings.
    public func samplePoints(_ samples: [MetricSample], schedule: SleepSchedule? = nil) -> [MetricSeriesPoint] {
        guard let start = bucketStarts.first else { return [] }
        var groups: [Date: [MetricSample]] = [:]
        let metrics = item.metrics
        for sample in samples where sample.sampledAt <= now && sample.eligible && metrics.contains(sample.metric) {
            guard item == .restingHeartRate || sample.period == item.period else { continue }
            let date = granularity == .hourly ? calendar.dateInterval(of: .hour, for: sample.sampledAt)?.start
                : sample.referenceDay(in: calendar, sleepSchedule: schedule)
            if let date, date >= start, date <= now { groups[date, default: []].append(sample) }
        }
        return groups.compactMap { date, samples in
            for metric in metrics {
                let selected = samples.filter { $0.metric == metric }
                if let summary = modeledSummary(selected) {
                    return MetricSeriesPoint(date: date, value: metric.physical(summary.value), metric: metric)
                }
            }
            return nil
        }.sorted { $0.date < $1.date }
    }

    /// Longer periods weight observed days equally. HRV sources retain separate physical baselines.
    public func aggregate(_ points: [MetricSeriesPoint]) -> [MetricSeriesPoint] {
        guard let start = bucketStarts.first else { return [] }
        var groups: [Date: [MetricSeriesPoint]] = [:]
        for point in points where point.date >= start && point.date <= now && point.value.isFinite {
            guard let bucket = calendar.dateInterval(of: granularity.component, for: point.date)?.start else { continue }
            groups[bucket, default: []].append(point)
        }
        return bucketStarts.compactMap { date in
            guard let group = groups[date] else { return nil }
            if item == .activeEnergy {
                let values = group.filter { $0.metric == nil && $0.value >= 0 }
                guard !values.isEmpty else { return nil }
                return MetricSeriesPoint(date: date, value: values.reduce(0) { $0 + $1.value })
            }
            for metric in item.metrics {
                let values = group.filter { $0.metric == metric && metric.accepts($0.value) }.map(\.value)
                guard !values.isEmpty else { continue }
                let value = metric.isHRV ? exp(median(values.map(log))) : values.reduce(0, +) / Double(values.count)
                return MetricSeriesPoint(date: date, value: value, metric: metric)
            }
            return nil
        }
    }
}
