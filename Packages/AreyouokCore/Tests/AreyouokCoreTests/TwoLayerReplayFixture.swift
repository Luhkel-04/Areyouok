import Foundation
import AreyouokCore

/// The same five-minute inputs compile against ADR-015 and the adaptive engine.
enum TwoLayerReplayFixture {
    enum Night { case ordinary, restored, spike, short, gates }
    enum Afternoon { case steady, load, relaxed, expired }

    struct Day {
        var night: Night = .ordinary
        var afternoon: Afternoon = .steady
        var sleepMissing = false
        var rmssdMissing = false
        var feeling: Feeling = .normal
    }

    static let calendar = ScenarioNight.calendar
    static let days: [Day] = [
        .init(), .init(night: .spike), .init(), .init(rmssdMissing: true), .init(), .init(),
        .init(night: .restored, afternoon: .load), .init(night: .restored, afternoon: .load),
        .init(night: .short, afternoon: .relaxed), .init(night: .gates, afternoon: .relaxed),
        .init(sleepMissing: true), .init(afternoon: .expired),
        .init(afternoon: .relaxed, feeling: .unwell), .init(night: .gates, afternoon: .load)
    ]

    static func wake(_ index: Int) -> Date { FiveMinuteFixture.wake(index) }

    static func samples(_ day: Day, index: Int) -> [MetricSample] {
        let end = wake(index)
        var result: [MetricSample] = []
        func add(_ metric: Metric, _ value: Double, offset: Double, night: Bool) {
            if !(day.rmssdMissing && metric == .hrvRMSSD) {
                result.append(.init(metric, value, at: end.addingTimeInterval(offset), period: night ? .night : .daytime))
            }
        }

        if !day.sleepMissing {
            add(.sleepMinutes, day.night == .short ? 338 : day.night == .restored ? 500 : 450, offset: 0, night: true)
            add(.awakeMinutes, day.night == .short ? 70 : 25, offset: 0, night: true)
        }
        for slot in 0..<96 {
            let offset = Double(slot - 96) * 300
            let jitter = 0.015 * sin(Double(slot + index) * .pi / 6)
            let shift = day.night == .restored ? 0.28 : 0
            let spike = day.night == .spike && slot == 95
            add(.hrvRMSSD, 40 * exp(jitter + shift + (spike ? -1 : 0)), offset: offset, night: true)
            add(.hrvSDNN, 50 * exp(jitter + shift * 0.15 / 0.18 + (spike ? -1 : 0)), offset: offset, night: true)
            add(.heartRate, spike ? 110 : 60 + jitter, offset: offset, night: true)
            add(.respiratoryRate, day.night == .gates ? 20 : 16, offset: offset, night: true)
            add(.oxygenPercent, 97, offset: offset, night: true)
        }
        add(.restingHeartRate, 62, offset: 0, night: false)
        add(.wristTemperature, day.night == .gates ? 36.7 : 36.2, offset: 0, night: true)

        let afternoon = day.afternoon == .expired ? 5.0 : 10.0
        for slot in 0..<24 {
            let offset = afternoon * 3600 + Double(slot - 23) * 300
            let jitter = Double(slot % 3 - 1)
            let pulse = day.afternoon == .load ? 120.0 : day.afternoon == .relaxed ? 62.0 : 75.0
            let shift = day.afternoon == .load ? -0.55 : day.afternoon == .relaxed ? 0.50 : 0
            add(.heartRate, pulse + jitter, offset: offset, night: false)
            add(.hrvRMSSD, 40 * exp(shift + jitter * 0.01), offset: offset, night: false)
            add(.hrvSDNN, 45 * exp(shift * 0.15 / 0.18 + jitter * 0.01), offset: offset, night: false)
        }
        return result
    }

    static func assess(_ day: Day, index: Int, history: [MetricSample], hoursAfterWake: Double) -> VitalitySnapshot {
        let now = wake(index).addingTimeInterval(hoursAfterWake * 3600)
        let readings = samples(day, index: index)
        let baseline = PersonalBaselineEngine().build(history: history + readings, at: now, calendar: calendar)
        return LocalVitalityEngine.assess(.init(samples: history + readings, feeling: day.feeling),
                                         baseline: baseline, at: now, calendar: calendar)
    }

    static var reference: [MetricSample] { (-14..<0).flatMap { samples(.init(), index: $0) } }

    static func replay() -> [(morning: VitalitySnapshot, afternoon: VitalitySnapshot)] {
        var history = reference
        return days.enumerated().map { index, day in
            let morning = assess(day, index: index, history: history, hoursAfterWake: 0)
            let afternoon = assess(day, index: index, history: history, hoursAfterWake: 10)
            history += samples(day, index: index)
            return (morning, afternoon)
        }
    }

    enum OfficePhase: CaseIterable { case wake, office, spike, load, nap }

    static func officeSnapshot(phase: OfficePhase) -> VitalitySnapshot {
        let wake = wake(0)
        let office = wake.addingTimeInterval(4 * 3600)
        let load = office.addingTimeInterval(45 * 60)
        let recovered = load.addingTimeInterval(65 * 60)
        let now: Date
        switch phase {
        case .wake: now = wake
        case .office, .spike: now = office
        case .load: now = load
        case .nap: now = recovered
        }
        let mainSleep = DateInterval(start: wake.addingTimeInterval(-8 * 3600), end: wake)
        let night = wake.addingTimeInterval(-3 * 3600)
        var current = [
            MetricSample(.sleepMinutes, 469, at: wake, period: .night),
            MetricSample(.awakeMinutes, 25, at: wake, period: .night),
            MetricSample(.heartRate, 60, at: night, period: .night),
            MetricSample(.restingHeartRate, 62, at: wake),
            MetricSample(.respiratoryRate, 16, at: night, period: .night),
            MetricSample(.wristTemperature, 36.2, at: wake, period: .night),
            MetricSample(.oxygenPercent, 97, at: night, period: .night)
        ]
        for slot in 1...48 {
            let date = wake.addingTimeInterval(-Double(slot) * 300)
            current.append(.init(.hrvRMSSD, 40 * exp(0.18 * 0.78), at: date, period: .night))
        }
        for slot in 0...6 {
            let at = office.addingTimeInterval(-Double(slot) * 300)
            current.append(.init(.hrvRMSSD, 40, at: at))
            current.append(.init(.heartRate, phase == .spike && slot == 0 ? 170 : 75, at: at))
        }
        if phase == .load || phase == .nap {
            for slot in 0...6 {
                let at = load.addingTimeInterval(-Double(slot) * 300)
                current.append(.init(.hrvRMSSD, 40 * exp(-0.18 * 1.32), at: at))
                current.append(.init(.heartRate, 75 + 7.5 * 1.20, at: at))
            }
        }
        let napEnd = recovered.addingTimeInterval(-20 * 60)
        let nap = phase == .nap ? NapSummary(interval: DateInterval(start: napEnd.addingTimeInterval(-25 * 60), end: napEnd),
                                            asleepMinutes: 25) : nil
        let check = phase == .nap ? QuickCheckSummary(at: recovered, meanBPM: 75, peakBPM: 81,
                                                      standardDeviationBPM: 3, changeBPM: -5) : nil
        if phase == .nap {
            for slot in 0...3 {
                let at = recovered.addingTimeInterval(-Double(slot) * 300)
                current.append(.init(.hrvRMSSD, 40 * exp(0.18 * 0.88), at: at))
                current.append(.init(.heartRate, 75, at: at))
            }
        }
        let baseline = PersonalBaselineEngine().build(history: reference + current, at: now, calendar: calendar)
        return LocalVitalityEngine.assess(.init(samples: current, quickCheck: check, mainSleep: mainSleep, nap: nap),
                                          baseline: baseline, at: now, calendar: calendar)
    }
}
