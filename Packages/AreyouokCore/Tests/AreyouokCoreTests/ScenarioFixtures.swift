import Foundation
import AreyouokCore

/// Identical physical inputs for both revisions. Older engines don't know the RMSSD metric.
struct ScenarioNight {
    var sleep = 450.0, awake = 25.0
    var rmssd = 40.0, sdnn = 50.0, heart = 60.0, resting = 62.0
    var respiration = 16.0, temperature = 36.2, oxygen = 97.0
    var dayHeart = 75.0, daySDNN = 45.0
    var lastPulse: Double?
    var sparse = false

    static let cases: [(String, Self)] = [
        ("steady", Self()),
        ("restored", Self(sleep: 500, rmssd: 40 * exp(0.27), sdnn: 50 * exp(0.225),
                          heart: 52.5, resting: 58, daySDNN: 45 * exp(0.15))),
        ("spike", Self(lastPulse: 105, sparse: true)),
        ("stress", Self(sleep: 340, awake: 45, rmssd: 30, sdnn: 37, heart: 72, resting: 72,
                        respiration: 17.3, temperature: 36.30, oxygen: 96.5, dayHeart: 90, daySDNN: 35)),
        ("concurrent", Self(sleep: 390, awake: 45, rmssd: 24, sdnn: 31, heart: 83, resting: 76,
                            respiration: 19.5, temperature: 36.65, oxygen: 92, dayHeart: 98, daySDNN: 30))
    ]

    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()
    static let now = calendar.date(from: .init(year: 2026, month: 11, day: 30, hour: 16))!

    func samples(daysAgo: Int = 0) -> [MetricSample] {
        let day = Self.calendar.date(byAdding: .day, value: -daysAgo, to: Self.calendar.startOfDay(for: Self.now))!
        func at(_ hour: Int) -> Date { day.addingTimeInterval(Double(hour) * 3600) }
        var result = [MetricSample(.sleepMinutes, sleep, at: at(7), period: .night),
                      MetricSample(.awakeMinutes, awake, at: at(7), period: .night),
                      MetricSample(.heartRate, dayHeart, at: at(16)), MetricSample(.hrvSDNN, daySDNN, at: at(16))]
        if !sparse { result.append(MetricSample(.restingHeartRate, resting, at: at(8))) }
        for hour in 1...5 {
            var readings: [(Metric, Double)] = [(.heartRate, hour == 5 ? lastPulse ?? heart : heart),
                                                (.hrvSDNN, sdnn), (.respiratoryRate, respiration)]
            if let metric = Metric(rawValue: "hrvRMSSD") { readings.append((metric, rmssd)) }
            if !sparse { readings += [(.wristTemperature, temperature), (.oxygenPercent, oxygen)] }
            result += readings.map { MetricSample($0.0, $0.1, at: at(hour), period: .night) }
        }
        return result
    }

    func assess() -> VitalitySnapshot {
        let history = (1...14).flatMap { ScenarioNight().samples(daysAgo: $0) }
        let baseline = PersonalBaselineEngine().build(history: history, at: Self.now, calendar: Self.calendar)
        return LocalVitalityEngine.assess(AssessmentInput(samples: samples()), baseline: baseline,
                                         at: Self.now, calendar: Self.calendar)
    }
}
