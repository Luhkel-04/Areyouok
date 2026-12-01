import Foundation

public enum Freshness: String, Codable, Sendable {
    case realtime, recent, stale, overnight, daily, missing

    public static func classify(_ sample: MetricSample?, at now: Date, calendar: Calendar,
                                sleepSchedule: SleepSchedule? = nil) -> Self {
        guard let sample, sample.metric.accepts(sample.value), sample.sampledAt <= now else { return .missing }
        if sample.metric == .restingHeartRate {
            return dailyWeight(sample, at: now, calendar: calendar) > 0 ? .daily : .stale
        }
        if sample.period == .night {
            return sample.referenceDay(in: calendar, sleepSchedule: sleepSchedule) == calendar.startOfDay(for: now)
                ? .overnight : .stale
        }
        return daytimeLevel(age: now.timeIntervalSince(sample.sampledAt))
    }

    static func daytimeLevel(age: TimeInterval) -> Self {
        switch age {
        case ..<0: return .missing
        case ...900: return .realtime
        case ...3600: return .recent
        default: return .stale
        }
    }

    /// Daytime influence is full through 15 minutes and reaches zero at four hours.
    static func daytimeWeight(age: TimeInterval) -> Double {
        guard age >= 0 else { return 0 }
        if age <= 900 { return 1 }
        if age <= 3600 { return 1 - 0.4 * (age - 900) / 2700 }
        return max(0, 0.6 * (14400 - age) / 10800)
    }

    static func dailyWeight(_ sample: MetricSample, at now: Date, calendar: Calendar) -> Double {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let day = sample.referenceDay(in: calendar)
        let hours = now.timeIntervalSince(sample.sampledAt) / 3600
        guard (yesterday...today).contains(day), hours >= 0 else { return 0 }
        return min(1, max(0, (36 - hours) / 12))
    }
}
