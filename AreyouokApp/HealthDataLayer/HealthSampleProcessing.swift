import Foundation
import AreyouokCore

struct HealthData: Sendable {
    var samples: [MetricSample] = []
    var sleep: [SleepEpisode] = []
    var failedMetrics: Set<Metric> = []

    func latestSleep(at date: Date) -> SleepEpisode? {
        sleep.last { $0.interval.end <= date }
    }
}

struct SleepEpisode: Sendable {
    let interval: DateInterval
    let asleepMinutes: Double
    let awakeMinutes: Double?
    let stages: SleepStages?
    var asleepIntervals: [DateInterval]? = nil

    var samples: [MetricSample] {
        var result = [MetricSample(.sleepMinutes, asleepMinutes, at: interval.end, period: .night, referenceDate: interval.end)]
        if let awakeMinutes {
            result.append(MetricSample(.awakeMinutes, awakeMinutes, at: interval.end, period: .night, referenceDate: interval.end))
        }
        return result
    }
}

enum HealthSampleProcessing {
    enum SleepKind: Hashable, Sendable {
        case asleep, core, deep, rem, awake

        var isStage: Bool { self == .core || self == .deep || self == .rem }
    }

    struct SleepRecord: Sendable {
        let interval: DateInterval
        let kind: SleepKind
        let source: String
    }

    static func sleepEpisodes(from records: [SleepRecord], calendar: Calendar) -> [SleepEpisode] {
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
            guard let first = session.first, let last = session.last,
                  let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: first.start),
                  let morning = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: first.start),
                  first.start >= evening || first.start < morning else { return nil }
            let span = DateInterval(start: first.start, end: last.end)
            guard span.duration <= 24 * 3600 else { return nil }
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
                                stages: stages, asleepIntervals: asleep)
        }
        let byNight = Dictionary(grouping: candidates) { calendar.startOfDay(for: $0.interval.end) }
        let selected = byNight.values.compactMap { episodes in episodes.max(by: shorterEpisode) }
        return selected.sorted { $0.interval.end < $1.interval.end }
    }

    private static func shorterEpisode(_ lhs: SleepEpisode, _ rhs: SleepEpisode) -> Bool {
        if lhs.asleepMinutes == rhs.asleepMinutes { return lhs.interval.end < rhs.interval.end }
        return lhs.asleepMinutes < rhs.asleepMinutes
    }

    private static func preferredSource(_ sources: [String: [SleepRecord]]) -> String? {
        let coverage = sources.mapValues { records in duration(union(records.map(\.interval))) }
        return coverage.keys.sorted().max { coverage[$0, default: 0] < coverage[$1, default: 0] }
    }

    static func classify(_ samples: [MetricSample], sleep: [SleepEpisode], calendar: Calendar) -> [MetricSample] {
        let nights = Dictionary(grouping: sleep) { calendar.startOfDay(for: $0.interval.end) }
        return samples.compactMap { sample in
            if sample.metric == .restingHeartRate { return sample }
            let searchDay = nightDate(for: sample.sampledAt, calendar: calendar)
            let expected = nights[searchDay]?.first
            let episode = expected?.interval.contains(sample.sampledAt) == true ? expected
                : sleep.first { $0.interval.contains(sample.sampledAt) } ?? expected
            let isNight = episode.map { ($0.asleepIntervals ?? [$0.interval]).contains { $0.contains(sample.sampledAt) } }
                ?? (calendar.component(.hour, from: sample.sampledAt) < 6)
            switch sample.metric {
            case .respiratoryRate where !isNight, .oxygenPercent where !isNight:
                return nil
            default:
                return MetricSample(sample.metric, sample.value, at: sample.sampledAt,
                                    period: isNight || sample.metric == .wristTemperature ? .night : .daytime,
                                    referenceDate: isNight || sample.metric == .wristTemperature ? episode?.interval.end ?? searchDay : nil,
                                    estimatedNight: isNight && episode == nil && sample.metric != .wristTemperature)
            }
        }
    }

    private static func nightDate(for date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        guard calendar.component(.hour, from: date) >= 18 else { return day }
        return calendar.date(byAdding: .day, value: 1, to: day) ?? day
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
