import Foundation

extension Metric {
    // Centers in display units; scales in modeling units (natural log for HRV).
    var reference: (center: Double, scale: Double) {
        switch self {
        case .sleepMinutes: return (450, 60)
        case .awakeMinutes: return (25, 15)
        case .restingHeartRate: return (65, 8)
        case .respiratoryRate: return (16, 2)
        case .oxygenPercent: return (97, 1.5)
        case .wristTemperature: return (0, 0.25)
        case .heartRate: return (75, 15)
        case .hrvSDNN: return (45, 0.30)
        case .hrvRMSSD: return (40, 0.36)
        }
    }
}

fileprivate struct BaselineSeries: Hashable, Sendable {
    let metric: Metric
    let night: Bool

    init(_ metric: Metric, _ period: SamplePeriod) {
        self.metric = metric
        night = (metric == .heartRate || metric.isHRV) && period == .night
    }
}

public struct PersonalBaseline: Sendable {
    public struct Entry: Sendable {
        public let center: Double?  // Physical units for display.
        public let scale: Double
        public let days: Int
        public var isBuilding: Bool { days < 5 }
        public var progressNote: String? {
            isBuilding ? "个人基线建立中（已收集 \(days)/14 天）" : nil
        }
    }

    fileprivate let entries: [BaselineSeries: Entry]
    fileprivate let today: Date
    fileprivate let previousResting: Entry

    public func entry(for metric: Metric, period: SamplePeriod = .daytime, referenceDay: Date? = nil) -> Entry {
        if metric == .restingHeartRate, let referenceDay, referenceDay < today { return previousResting }
        return entries[BaselineSeries(metric, period)]!
    }

    public func deviation(for metric: Metric, value: Double, period: SamplePeriod = .daytime,
                          referenceDay: Date? = nil) -> Double? {
        let entry = entry(for: metric, period: period, referenceDay: referenceDay)
        guard let center = entry.center, metric.accepts(value) else { return nil }
        return (metric.modeled(value) - metric.modeled(center)) / entry.scale
    }
}

public struct PersonalBaselineEngine {
    public let windowDays: Int

    public init(windowDays: Int = 14) { self.windowDays = min(30, max(14, windowDays)) }

    public func build(history: [MetricSample], at now: Date, calendar: Calendar) -> PersonalBaseline {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -windowDays, to: today)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let previousStart = calendar.date(byAdding: .day, value: -1, to: start)!
        var groups: [BaselineSeries: [Date: [MetricSample]]] = [:]
        for sample in history where sample.sampledAt <= now && sample.eligible {
            let day = sample.referenceDay(in: calendar)
            guard day < today, day >= (sample.metric == .restingHeartRate ? previousStart : start) else { continue }
            groups[BaselineSeries(sample.metric, sample.period), default: [:]][day, default: []].append(sample)
        }
        var entries: [BaselineSeries: PersonalBaseline.Entry] = [:]
        var previousResting = summarize(.restingHeartRate, days: [])
        for metric in Metric.allCases {
            for period in [SamplePeriod.daytime, .night] {
                let key = BaselineSeries(metric, period)
                guard entries[key] == nil else { continue }
                let daily = groups[key, default: [:]].mapValues(modeledMedian)
                entries[key] = summarize(metric, days: daily.compactMap { $0.key >= start ? $0.value : nil })
                if metric == .restingHeartRate {
                    previousResting = summarize(metric, days: daily.compactMap { $0.key < yesterday ? $0.value : nil })
                }
            }
        }
        return PersonalBaseline(entries: entries, today: today, previousResting: previousResting)
    }

    private func summarize(_ metric: Metric, days: [Double]) -> PersonalBaseline.Entry {
        let reference = metric.reference
        guard !days.isEmpty else {
            return .init(center: metric == .wristTemperature ? nil : reference.center, scale: reference.scale, days: 0)
        }
        let center = median(days)
        let scale = max(reference.scale / 2, 1.4826 * median(days.map { abs($0 - center) }))
        let share = min(1, Double(days.count) / 5)
        let prior = metric.modeled(reference.center)
        let blended = metric == .wristTemperature || share == 1 ? center : prior + share * (center - prior)
        return .init(center: metric.physical(blended), scale: reference.scale + share * (scale - reference.scale),
                     days: days.count)
    }
}
