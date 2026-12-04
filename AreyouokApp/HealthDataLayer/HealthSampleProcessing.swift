import Foundation
import AreyouokCore

struct HealthData: Sendable {
    var samples: [MetricSample] = []
    var sleep: [SleepEpisode] = []
    var workouts: [WorkoutRecord] = []
    var activityBuckets: [ActivityBucket] = []
    var dailyBasalEnergyKcal: Double?
    var failedMetrics: Set<Metric> = []
    var readings: HealthReadings?
    var derivedRMSSD: [MetricSample] = []

    func latestSleep(at date: Date) -> SleepEpisode? {
        sleep.last { $0.interval.end <= date }
    }

    mutating func reclassify(calendar: Calendar, schedule: SleepSchedule?) {
        guard let readings else { return }
        let oldWindows = Dictionary(uniqueKeysWithValues: sleep.map { ($0.interval.end, $0.hrvWindows) })
        sleep = HealthSampleProcessing.sleepEpisodes(from: readings.sleep, calendar: calendar, schedule: schedule)
        let unchanged = Set(sleep.filter { oldWindows[$0.interval.end] == $0.hrvWindows }.map(\.interval.end))
        derivedRMSSD = derivedRMSSD.filter { !$0.estimatedNight && $0.referenceDate.map(unchanged.contains) == true }
        samples = HealthSampleProcessing.classify(readings.quantities, sleep: sleep, calendar: calendar, schedule: schedule)
        samples += sleep.flatMap(\.samples) + derivedRMSSD
    }
}

struct HealthReadings: Sendable {
    let quantities: [MetricSample]
    let sleep: [HealthSampleProcessing.SleepRecord]
}

struct SleepEpisode: Sendable {
    let interval: DateInterval
    let asleepMinutes: Double
    let awakeMinutes: Double?
    let stages: SleepStages?
    var asleepIntervals: [DateInterval]? = nil
    var hrvIntervals: [DateInterval]? = nil

    var hrvWindows: [DateInterval] { hrvIntervals ?? asleepIntervals ?? [interval] }

    var samples: [MetricSample] {
        var result = [MetricSample(.sleepMinutes, asleepMinutes, at: interval.end, period: .night, referenceDate: interval.end)]
        if let awakeMinutes {
            result.append(MetricSample(.awakeMinutes, awakeMinutes, at: interval.end, period: .night, referenceDate: interval.end))
        }
        return result
    }
}

enum HealthSampleProcessing {
    static func activityBuckets(energy: [DateInterval: Double], exercise: [DateInterval: Double],
                                samples: [MetricSample]) -> [ActivityBucket] {
        let spans = Set(energy.keys).union(exercise.keys).sorted { $0.start < $1.start }
        guard !spans.isEmpty else { return [] }
        let pulse = samples.filter {
            $0.metric == .heartRate && $0.period == .daytime && $0.metric.accepts($0.value)
        }.sorted { $0.sampledAt < $1.sampledAt }
        var index = pulse.startIndex
        return spans.compactMap { span in
            while index < pulse.endIndex, pulse[index].sampledAt < span.start { index += 1 }
            let start = index
            var total = 0.0
            while index < pulse.endIndex, pulse[index].sampledAt < span.end {
                total += pulse[index].value
                index += 1
            }
            let average = index > start ? total / Double(index - start) : nil
            return ActivityBucket(interval: span, activeEnergyKcal: energy[span, default: 0],
                                  exerciseMinutes: min(span.duration / 60, exercise[span, default: 0]),
                                  averageHeartRate: average)
        }
    }

    static func dailyBasalEnergy(_ totals: [DateInterval: Double]) -> Double? {
        let days = totals.compactMap { span, energy -> Double? in
            guard span.duration > 0 else { return nil }
            let daily = energy * 86_400 / span.duration
            return (900...4000).contains(daily) ? daily : nil
        }.sorted()
        guard !days.isEmpty else { return nil }
        return (days[(days.count - 1) / 2] + days[days.count / 2]) / 2
    }

    struct HRVWindow {
        let interval: DateInterval
        let wake: Date
        var estimated = false
    }

    enum SleepKind: Hashable, Sendable {
        case asleep, core, deep, rem, awake

        var isStage: Bool { self == .core || self == .deep || self == .rem }
    }

    struct SleepRecord: Sendable {
        let interval: DateInterval
        let kind: SleepKind
        let source: String
    }

    static func sleepEpisodes(from records: [SleepRecord], calendar: Calendar,
                              schedule: SleepSchedule? = nil) -> [SleepEpisode] {
        let intervals = union(records.filter { $0.kind != .awake }.map(\.interval))
        var sessions: [[DateInterval]] = []
        for interval in intervals {
            if let last = sessions.last?.last, interval.start.timeIntervalSince(last.end) <= 90 * 60 {
                sessions[sessions.count - 1].append(interval)
            } else {
                sessions.append([interval])
            }
        }
        let candidates = sessions.compactMap { session -> SleepEpisode? in
            guard let first = session.first, let last = session.last else { return nil }
            let span = DateInterval(start: first.start, end: last.end)
            let startHour = calendar.component(.hour, from: span.start)
            guard span.duration <= 24 * 3600, schedule != nil || startHour >= 18 || startHour < 10 else { return nil }
            let matching = records.compactMap { record -> SleepRecord? in
                guard let clipped = overlap(record.interval, span) else { return nil }
                return SleepRecord(interval: clipped, kind: record.kind, source: record.source)
            }
            let detailed = Dictionary(grouping: matching.filter { $0.kind.isStage }, by: \.source)
            let detailedSource = preferredSource(detailed)
            let chosen = matching.filter { detailedSource == nil || $0.source == detailedSource }
            let asleep = union(chosen.filter { $0.kind != .awake }.map(\.interval))
            guard let start = asleep.first?.start, let end = asleep.last?.end else { return nil }
            let interval = DateInterval(start: start, end: end)
            let awake = chosen.filter { $0.kind == .awake }.compactMap { overlap($0.interval, interval) }
            let awakeIntervals = union(awake)
            let awakeTime = duration(awakeIntervals) - intersectionDuration(awakeIntervals, asleep)
            let stages = detailedSource.flatMap { detailed[$0] }.flatMap(stageMinutes)
            return SleepEpisode(interval: interval, asleepMinutes: duration(asleep) / 60,
                                awakeMinutes: stages != nil || !awake.isEmpty ? max(0, awakeTime / 60) : nil,
                                stages: stages, asleepIntervals: asleep,
                                hrvIntervals: hrvIntervals(in: interval, awake: awakeIntervals))
        }
        let byNight = Dictionary(grouping: candidates) { calendar.startOfDay(for: $0.interval.end) }
        let selected = byNight.values.compactMap { episodes in episodes.max(by: shorterEpisode) }
        return selected.sorted { $0.interval.end < $1.interval.end }
    }

    private static func shorterEpisode(_ lhs: SleepEpisode, _ rhs: SleepEpisode) -> Bool {
        if lhs.asleepMinutes == rhs.asleepMinutes { return lhs.interval.end < rhs.interval.end }
        return lhs.asleepMinutes < rhs.asleepMinutes
    }

    // Unlabeled time inside the selected sleep episode can contain valid HRV measurements.
    // Explicit wake intervals win even when an unspecified asleep record overlaps them.
    private static func hrvIntervals(in span: DateInterval, awake: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        var start = span.start
        for gap in awake {
            if start < gap.start { result.append(.init(start: start, end: gap.start)) }
            start = gap.end
        }
        if start < span.end { result.append(.init(start: start, end: span.end)) }
        return result
    }

    private static func preferredSource(_ sources: [String: [SleepRecord]]) -> String? {
        let coverage = sources.mapValues { records in duration(union(records.map(\.interval))) }
        return coverage.keys.sorted().max { coverage[$0, default: 0] < coverage[$1, default: 0] }
    }

    static func classify(_ samples: [MetricSample], sleep: [SleepEpisode], calendar: Calendar,
                         schedule: SleepSchedule? = nil) -> [MetricSample] {
        let nights = Dictionary(grouping: sleep) { calendar.startOfDay(for: $0.interval.end) }
        var estimates: [Date: DateInterval] = [:]
        return samples.compactMap { sample in
            if sample.metric == .restingHeartRate { return sample }
            let searchDay = SleepSchedule.nightReferenceDay(for: sample.sampledAt, in: calendar, schedule: schedule)
            let expected = nights[searchDay]?.first
            let episode = expected?.interval.contains(sample.sampledAt) == true ? expected
                : sleep.first { $0.interval.contains(sample.sampledAt) } ?? expected
            let isHRV = sample.metric == .hrvRMSSD || sample.metric == .hrvSDNN
            let isNight = episode.map { episode in
                if !isHRV { return (episode.asleepIntervals ?? [episode.interval]).contains { $0.contains(sample.sampledAt) } }
                return episode.hrvWindows.contains { window in
                    window.start <= sample.sampledAt && (sample.sampledAt < window.end ||
                        (sample.sampledAt == episode.interval.end && window.end == episode.interval.end))
                }
            } ?? {
                guard let window = estimates[searchDay] ?? estimatedWindow(on: searchDay, calendar: calendar, schedule: schedule)
                else { return false }
                estimates[searchDay] = window
                return window.start <= sample.sampledAt && sample.sampledAt < window.end
            }()
            switch sample.metric {
            case .respiratoryRate where !isNight, .oxygenPercent where !isNight:
                return nil
            case .heartRate where !isNight && episode?.interval.contains(sample.sampledAt) == true,
                 .hrvRMSSD where !isNight && episode?.interval.contains(sample.sampledAt) == true,
                 .hrvSDNN where !isNight && episode?.interval.contains(sample.sampledAt) == true:
                return nil
            default:
                return MetricSample(sample.metric, sample.value, at: sample.sampledAt,
                                    period: isNight || sample.metric == .wristTemperature ? .night : .daytime,
                                    referenceDate: isNight || sample.metric == .wristTemperature ? episode?.interval.end ?? searchDay : nil,
                                    estimatedNight: isNight && episode == nil && sample.metric != .wristTemperature)
            }
        }
    }

    static func hrvWindows(sleep: [SleepEpisode], from start: Date, through end: Date,
                           calendar: Calendar, schedule: SleepSchedule?) -> [HRVWindow] {
        var windows = sleep.flatMap { episode in
            episode.hrvWindows.map { HRVWindow(interval: $0, wake: episode.interval.end) }
        }
        let recorded = Set(sleep.map { calendar.startOfDay(for: $0.interval.end) })
        let recordedSpans = union(sleep.map(\.interval))
        let last = SleepSchedule.nightReferenceDay(for: end, in: calendar, schedule: schedule)
        var day = calendar.startOfDay(for: start)
        let querySpan = DateInterval(start: start, end: end)
        while day <= last {
            if !recorded.contains(day), let estimate = estimatedWindow(on: day, calendar: calendar, schedule: schedule),
               let clipped = overlap(querySpan, estimate) {
                let occupied = recordedSpans.compactMap { overlap($0, clipped) }
                windows += hrvIntervals(in: clipped, awake: occupied).map {
                    HRVWindow(interval: $0, wake: day, estimated: true)
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        return windows
    }

    private static func estimatedWindow(on day: Date, calendar: Calendar, schedule: SleepSchedule?) -> DateInterval? {
        if let schedule { return schedule.estimatedNightWindow(forWakeDay: day, in: calendar) }
        guard let end = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day), end > day else { return nil }
        return DateInterval(start: day, end: end)
    }

    private static func stageMinutes(_ records: [SleepRecord]) -> SleepStages? {
        let byStage = Dictionary(grouping: records, by: \.kind).mapValues { union($0.map(\.interval)) }
        var assigned: [DateInterval] = []
        var minutes: [SleepKind: Double] = [:]
        for stage in [SleepKind.deep, .rem, .core] {
            let intervals = byStage[stage, default: []]
            minutes[stage] = (duration(intervals) - intersectionDuration(intervals, assigned)) / 60
            assigned = union(assigned + intervals)
        }
        return SleepStages(coreMinutes: minutes[.core, default: 0], deepMinutes: minutes[.deep, default: 0],
                           remMinutes: minutes[.rem, default: 0])
    }

    private static func overlap(_ lhs: DateInterval, _ rhs: DateInterval) -> DateInterval? {
        let start = max(lhs.start, rhs.start), end = min(lhs.end, rhs.end)
        guard end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func intersectionDuration(_ lhs: [DateInterval], _ rhs: [DateInterval]) -> TimeInterval {
        lhs.reduce(0) { total, interval in
            total + rhs.reduce(0) { $0 + (overlap(interval, $1)?.duration ?? 0) }
        }
    }

    private static func duration(_ intervals: [DateInterval]) -> TimeInterval {
        intervals.reduce(0) { $0 + $1.duration }
    }

    private static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, last.end >= interval.start {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }
}
