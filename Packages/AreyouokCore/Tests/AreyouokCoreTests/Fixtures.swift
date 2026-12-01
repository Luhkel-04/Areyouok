import Foundation
import AreyouokCore

enum Fixture {
    static let now = Date(timeIntervalSince1970: 1_800_014_400) // 12:00 UTC
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    static func sample(_ metric: Metric, _ value: Double, age: Double = 0, night: Bool = false) -> MetricSample {
        MetricSample(metric, value, at: now.addingTimeInterval(-age), period: night ? .night : .daytime)
    }
    static func history(_ days: Int, metric: Metric = .heartRate, value: Double = 75) -> [MetricSample] {
        let night = ![Metric.heartRate, .hrvSDNN, .restingHeartRate].contains(metric)
        return (1...days).map { sample(metric, value, age: 86400 * Double($0), night: night) }
    }
    static func baseline(_ history: [MetricSample] = [], days: Int = 14) -> PersonalBaseline {
        PersonalBaselineEngine(windowDays: days).build(history: history, at: now, calendar: calendar)
    }
    static func assess(_ samples: [MetricSample] = [], feeling: Feeling = .normal,
                       check: QuickCheckSummary? = nil, history: [MetricSample] = [],
                       context: ActivityContext = .fitness) -> VitalitySnapshot {
        let input = AssessmentInput(samples: samples, quickCheck: check, context: context, feeling: feeling)
        return LocalVitalityEngine.assess(input, baseline: baseline(history), at: now, calendar: calendar)
    }
}
