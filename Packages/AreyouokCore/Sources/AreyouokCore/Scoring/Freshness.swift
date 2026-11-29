import Foundation

public enum Freshness: String, Codable, Sendable {
    case realtime, recent, stale, overnight, missing

    public static func classify(_ sample: MetricSample?, at now: Date, calendar: Calendar) -> Self {
        guard let sample, sample.metric.accepts(sample.value), sample.sampledAt <= now else { return .missing }
        if sample.period == .night {
            let today = calendar.startOfDay(for: now)
            // Night samples carry their measurement or sleep-episode end time.
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
               let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: yesterday),
               sample.sampledAt >= evening { return .overnight }
            return .stale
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
}
