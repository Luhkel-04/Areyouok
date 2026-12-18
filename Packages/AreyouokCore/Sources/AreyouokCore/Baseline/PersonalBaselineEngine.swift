import Foundation

fileprivate struct BaselineSeries: Hashable, Codable, Sendable {
    let metric: Metric
    let night: Bool
    var usesPreviousDay: Bool { !night && (metric == .heartRate || metric.isHRV || metric == .restingHeartRate) }

    init(_ metric: Metric, _ period: SamplePeriod) {
        self.metric = metric
        night = (metric == .heartRate || metric.isHRV) && period == .night
    }
}

public struct PersonalBaseline: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        fileprivate static let buildingDays = 14
        public let center: Double?  // Physical units for display.
        public let personalCenter: Double?
        public let scale: Double
        public let days: Int
        public let isDrifted: Bool
        public var isBuilding: Bool { days < Self.buildingDays }
        public var progressNote: String? { progressNote(in: .zhHans) }

    public func progressNote(in language: AppLanguage) -> String? {
            isBuilding ? language.text("个人基线建立中（已收集 %@/%@ 天）", days, Self.buildingDays) : nil
        }
    }

    fileprivate let entries: [BaselineSeries: Entry]
    fileprivate let today: Date
    fileprivate let previousEntries: [BaselineSeries: Entry]

    fileprivate init(entries: [BaselineSeries: Entry], today: Date, previousEntries: [BaselineSeries: Entry]) {
        self.entries = entries
        self.today = today
        self.previousEntries = previousEntries
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try fields.decode([BaselineSeries: Entry].self, forKey: .entries)
        let previous = try fields.decode([BaselineSeries: Entry].self, forKey: .previousEntries)
        let today = try fields.decode(Date.self, forKey: .today)
        let series = Set(Metric.allCases.flatMap { metric in
            [BaselineSeries(metric, .daytime), BaselineSeries(metric, .night)]
        })
        func valid(_ entries: [BaselineSeries: Entry]) -> Bool {
            entries.allSatisfy { key, entry in
                entry.scale.isFinite && entry.scale > 0 && (0...30).contains(entry.days)
                    && (entry.center.map(key.metric.accepts) ?? true)
                    && (entry.personalCenter.map(key.metric.accepts) ?? true)
            }
        }
        guard today.timeIntervalSinceReferenceDate.isFinite, Set(entries.keys) == series,
              Set(previous.keys) == series.filter(\.usesPreviousDay), valid(entries), valid(previous) else {
            throw DecodingError.dataCorruptedError(forKey: .entries, in: fields, debugDescription: "Invalid baseline")
        }
        self.init(entries: entries, today: today, previousEntries: previous)
    }

    public func isCurrent(at now: Date, calendar: Calendar) -> Bool {
        today == calendar.startOfDay(for: now)
    }

    public func entry(for metric: Metric, period: SamplePeriod = .daytime, referenceDay: Date? = nil) -> Entry {
        let key = BaselineSeries(metric, period)
        if let referenceDay, referenceDay < today, let previous = previousEntries[key] { return previous }
        return entries[key]!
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

    public func build(history: [MetricSample], profile: UserProfile = .default,
                      at now: Date, calendar: Calendar) -> PersonalBaseline {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -windowDays, to: today)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let previousStart = calendar.date(byAdding: .day, value: -1, to: start)!
        var groups: [BaselineSeries: [Date: [MetricSample]]] = [:]
        for sample in history where sample.sampledAt <= now && sample.eligible {
            let day = sample.referenceDay(in: calendar, sleepSchedule: profile.sleepSchedule)
            let key = BaselineSeries(sample.metric, sample.period)
            guard day < today, day >= (key.usesPreviousDay ? previousStart : start) else { continue }
            groups[key, default: [:]][day, default: []].append(sample)
        }
        var entries: [BaselineSeries: PersonalBaseline.Entry] = [:]
        var previousEntries: [BaselineSeries: PersonalBaseline.Entry] = [:]
        for metric in Metric.allCases {
            for period in [SamplePeriod.daytime, .night] {
                let key = BaselineSeries(metric, period)
                guard entries[key] == nil else { continue }
                let daily = groups[key, default: [:]].compactMapValues { modeledSummary($0)?.value }
                let reference = PopulationReference.spec(for: metric, period: period, profile: profile)
                entries[key] = summarize(metric, days: daily.compactMap { $0.key >= start ? $0.value : nil },
                                         reference: reference)
                if key.usesPreviousDay {
                    previousEntries[key] = summarize(metric, days: daily.compactMap { $0.key < yesterday ? $0.value : nil },
                                                     reference: reference)
                }
            }
        }
        return PersonalBaseline(entries: entries, today: today, previousEntries: previousEntries)
    }

    private func summarize(_ metric: Metric, days: [Double],
                           reference: PopulationReference.ReferenceSpec) -> PersonalBaseline.Entry {
        guard !days.isEmpty else {
            return .init(center: reference.center, personalCenter: nil, scale: reference.scale, days: 0, isDrifted: false)
        }
        let personal = median(days)
        let target: Double
        switch reference.softGuard {
        case .lower(let floor): target = max(personal, metric.modeled(floor))
        case .upper(let ceiling): target = min(personal, metric.modeled(ceiling))
        case nil: target = personal
        }
        let anchored = personal + 0.25 * (target - personal)
        let scale = max(reference.scale / 2, 1.4826 * median(days.map { abs($0 - personal) }))
        let share = min(1, Double(days.count) / Double(PersonalBaseline.Entry.buildingDays))
        let prior = reference.center.map(metric.modeled) ?? anchored
        let blended = share == 1 ? anchored : prior + share * (anchored - prior)
        return .init(center: metric.physical(blended), personalCenter: metric.physical(personal),
                     scale: reference.scale + share * (scale - reference.scale), days: days.count,
                     isDrifted: days.count >= 5 && target != personal)
    }
}
