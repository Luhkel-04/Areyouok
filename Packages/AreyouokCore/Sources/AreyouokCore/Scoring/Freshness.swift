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
        switch now.timeIntervalSince(sample.sampledAt) {
        case ...300: return .realtime
        case ...3600: return .recent
        default: return .stale
        }
    }

    /// Daytime evidence has full weight for 5 minutes and fades to zero by 6 hours.
    static func daytimeWeight(age: TimeInterval) -> Double {
        guard age >= 0 else { return 0 }
        if age <= 300 { return 1 }
        if age <= 3600 { return 1 - 0.4 * (age - 300) / 3300 }
        return max(0, 0.6 * (21600 - age) / 18000)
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
