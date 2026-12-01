import Foundation

extension Metric {
    func modeled(_ value: Double) -> Double { isHRV ? log(value) : value }
    func physical(_ value: Double) -> Double { isHRV ? exp(value) : value }
}

extension MetricSample {
    func referenceDay(in calendar: Calendar, sleepSchedule: SleepSchedule? = nil) -> Date {
        if let referenceDate { return calendar.startOfDay(for: referenceDate) }
        guard period == .night, metric != .restingHeartRate else { return calendar.startOfDay(for: sampledAt) }
        return SleepSchedule.nightReferenceDay(for: sampledAt, in: calendar, schedule: sleepSchedule)
    }

    var eligible: Bool {
        guard metric.accepts(value) else { return false }
        switch metric {
        case .heartRate, .restingHeartRate, .hrvSDNN, .hrvRMSSD: return true
        case .respiratoryRate, .oxygenPercent, .wristTemperature, .sleepMinutes, .awakeMinutes:
            return period == .night
        }
    }

    static func earlier(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.sampledAt != rhs.sampledAt { return lhs.sampledAt < rhs.sampledAt }
        return lhs.value < rhs.value
    }
}

func median(_ values: [Double]) -> Double {
    precondition(!values.isEmpty)
    let sorted = values.sorted(), mid = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
}

/// Absolute time keeps five-minute slots distinct even when local clocks repeat an hour.
public func hrvWindow(containing date: Date) -> Int {
    Int(floor(date.timeIntervalSinceReferenceDate / 300))
}

func fiveMinuteWindows(_ samples: [MetricSample]) -> [(at: Date, value: Double)] {
    Dictionary(grouping: samples) { hrvWindow(containing: $0.sampledAt) }.values.compactMap { slot in
        guard let last = slot.max(by: MetricSample.earlier) else { return nil }
        return (last.sampledAt, median(slot.map { last.metric.modeled($0.value) }))
    }.sorted { $0.at < $1.at }
}

/// An occupied five-minute slot gets one vote for HRV and waking pulse.
func modeledSummary(_ samples: [MetricSample]) -> (value: Double, windows: Int)? {
    guard let first = samples.first else { return nil }
    if first.metric.isHRV || (first.metric == .heartRate && first.period == .daytime) {
        let centers = fiveMinuteWindows(samples).map(\.value)
        return (median(centers), centers.count)
    }
    return (median(samples.map { first.metric.modeled($0.value) }), 0)
}
