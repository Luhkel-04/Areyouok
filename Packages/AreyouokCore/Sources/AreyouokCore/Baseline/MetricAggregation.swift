import Foundation

extension Metric {
    func modeled(_ value: Double) -> Double { isHRV ? log(value) : value }
    func physical(_ value: Double) -> Double { isHRV ? exp(value) : value }
}

extension MetricSample {
    func referenceDay(in calendar: Calendar) -> Date {
        if let referenceDate { return calendar.startOfDay(for: referenceDate) }
        let day = calendar.startOfDay(for: sampledAt)
        guard period == .night, metric != .restingHeartRate, calendar.component(.hour, from: sampledAt) >= 18
        else { return day }
        return calendar.date(byAdding: .day, value: 1, to: day) ?? day
    }

    var eligible: Bool {
        guard metric.accepts(value) else { return false }
        switch metric {
        case .heartRate, .restingHeartRate, .hrvSDNN: return true
        case .hrvRMSSD, .respiratoryRate, .oxygenPercent, .wristTemperature, .sleepMinutes, .awakeMinutes:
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

/// Both callers group by series and reference day first. Even HRV medians are taken in log space.
func modeledMedian(_ samples: [MetricSample]) -> Double {
    median(samples.map { $0.metric.modeled($0.value) })
}
