import Foundation
import AreyouokCore

/// Physical inputs shared by d16e663 and the current engine. The old revision only knows SDNN.
enum FiveMinuteFixture {
    static let calendar = ScenarioNight.calendar
    static let firstWake = calendar.date(from: .init(year: 2026, month: 11, day: 1, hour: 6))!
    static func wake(_ index: Int) -> Date { calendar.date(byAdding: .day, value: index, to: firstWake)! }

    static func night(_ index: Int) -> [MetricSample] {
        // 14 preceding reference nights, then 6 ordinary, 4 elevated, 4 suppressed HRV nights.
        let shift = index < 6 ? 0.0 : (index < 10 ? 0.37 : -0.40)
        let end = wake(index)
        var result: [MetricSample] = []
        for i in 0..<96 {
            let date = end.addingTimeInterval(Double(i - 96) * 300)
            let noise = 0.045 * sin(Double(i) * 0.41 + Double(index)) + 0.02 * cos(Double(index))
            let spike = i == 95 && index >= 0 && index < 6 ? (index.isMultiple(of: 2) ? -0.45 : 0.45) : 0
            let ratio = exp(shift + noise + spike)
            result.append(.init(.hrvSDNN, 50 * ratio, at: date, period: .night))
            if let rmssd = Metric(rawValue: "hrvRMSSD") {
                result.append(.init(rmssd, 40 * ratio, at: date, period: .night))
            }
            result.append(.init(.heartRate, 60, at: date, period: .night))
        }
        return result
    }

    static func replay() -> [VitalitySnapshot] {
        var previous = (-14..<0).flatMap(night)
        return (0..<14).map { index in
            let samples = night(index)
            let now = wake(index)
            let all = previous + samples
            let baseline = PersonalBaselineEngine().build(history: all, at: now, calendar: calendar)
            let snapshot = LocalVitalityEngine.assess(.init(samples: all), baseline: baseline, at: now, calendar: calendar)
            previous += samples
            return snapshot
        }
    }
}
