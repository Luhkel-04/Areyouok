import XCTest
@testable import AreyouokCore

final class RecoveryModelTests: XCTestCase {
    func testFiveReplayScenarios() throws {
        let results = ScenarioNight.cases.map { $0.1.assess() }
        XCTAssertEqual(results[0].score, 75)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(results[1].score), 85)
        XCTAssertLessThan(try XCTUnwrap(results[3].score), 65)
        XCTAssertLessThan(try XCTUnwrap(results[4].score), try XCTUnwrap(results[3].score))
        XCTAssertEqual(results[0].subscores, results[2].subscores)
        XCTAssertGreaterThan(try XCTUnwrap(results[1].subscores[.nightVitals]), 90)
        XCTAssertLessThan(try XCTUnwrap(results[3].subscores[.daytime]), 75)
        XCTAssertTrue(results[4].nightGate.isActive)
    }

    func testNormalNightsWithSeededNoiseRemainInRange() throws {
        var seed: UInt64 = 1729
        func jitter(_ radius: Double) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 11) / 9_007_199_254_740_992 * 2 - 1) * radius
        }
        // Build relative to the fixture's reference day, with the same calendar used to score it.
        let baseline = PersonalBaselineEngine().build(history: (1...14).flatMap { ScenarioNight().samples(daysAgo: $0) },
                                                       at: ScenarioNight.now, calendar: ScenarioNight.calendar)
        for (radius, expected): (Double, ClosedRange<Double>) in [(0.49, 73...77), (0.8, 72...81)] {
            for _ in 0..<256 {
                let samples = ScenarioNight().samples().map { sample -> MetricSample in
                    let scale = baseline.entry(for: sample.metric, period: sample.period).scale
                    let sampleRadius = radius < 0.5 && sample.period == .daytime && sample.metric != .restingHeartRate
                        ? 0.27 : radius
                    let offset = scale * jitter(sampleRadius)
                    let value = sample.metric.isHRV ? sample.value * exp(offset) : sample.value + offset
                    return MetricSample(sample.metric, value, at: sample.sampledAt, period: sample.period)
                }
                let snap = LocalVitalityEngine.assess(.init(samples: samples), baseline: baseline,
                                                      at: ScenarioNight.now, calendar: ScenarioNight.calendar)
                XCTAssertTrue(expected.contains(Double(try XCTUnwrap(snap.score))))
                XCTAssertTrue(snap.subscores.values.allSatisfy { expected.contains($0.rounded()) },
                              "\(snap.subscores) outside \(expected)")
            }
        }
    }

    func testIsolatedHighHRVAndLastBeatNoise() throws {
        let baseline = ScenarioNight().assess()
        let high = ScenarioNight(rmssd: 40 * exp(0.27)).assess()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(high.score) - XCTUnwrap(baseline.score), 4)
        XCTAssertGreaterThan(try XCTUnwrap(high.subscores[.nightVitals]) - XCTUnwrap(baseline.subscores[.nightVitals]), 7)
        XCTAssertEqual(high.evidence.first { $0.metric == .hrvRMSSD && $0.dimension == .nightVitals }?.impact, .favorable)
        XCTAssertTrue(high.keyDrivers.contains { $0.metric == .hrvRMSSD })
        let spiky = ScenarioNight(lastPulse: 105, sparse: true).assess()
        XCTAssertEqual(spiky.subscores, ScenarioNight(sparse: true).assess().subscores)
        let heart = try XCTUnwrap(spiky.evidence.first { $0.metric == .heartRate && $0.dimension == .nightVitals })
        XCTAssertEqual(heart.value, 60)
        XCTAssertEqual(heart.sampleCount, 5)
        XCTAssertEqual(heart.sampledAt, ScenarioNight.now.addingTimeInterval(-11 * 3600))
    }

    func testLogSymmetryEvenNightMedianAndSeparateBaselines() throws {
        let history = (1...14).flatMap { day in
            [Fixture.sample(.hrvSDNN, 90, age: Double(day) * 86400),
             Fixture.sample(.hrvSDNN, 50, age: Double(day) * 86400, night: true),
             Fixture.sample(.hrvRMSSD, 20, age: Double(day) * 86400, night: true),
             Fixture.sample(.hrvRMSSD, 80, age: Double(day) * 86400 + 7200, night: true),
             Fixture.sample(.hrvRMSSD, 800, age: Double(day) * 86400)]
        }
        let base = Fixture.baseline(history)
        XCTAssertEqual(try XCTUnwrap(base.entry(for: .hrvRMSSD, period: .night).center), 40, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.entry(for: .hrvSDNN, period: .night).center), 50, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(base.entry(for: .hrvSDNN).center), 90, accuracy: 1e-9)
        XCTAssertEqual(base.entry(for: .hrvRMSSD).days, 14)
        XCTAssertEqual(try XCTUnwrap(base.entry(for: .hrvRMSSD).personalCenter), 800, accuracy: 1e-9)
        for (metric, center) in [(Metric.hrvRMSSD, 40.0), (.hrvSDNN, 50)] {
            let up = try XCTUnwrap(base.deviation(for: metric, value: center * 1.25, period: .night))
            let down = try XCTUnwrap(base.deviation(for: metric, value: center / 1.25, period: .night))
            XCTAssertEqual(up, -down, accuracy: 1e-10)
        }
        let snap = Fixture.assess([Fixture.sample(.hrvRMSSD, 20, age: 90, night: true),
                                   Fixture.sample(.hrvRMSSD, 80, night: true)], history: history)
        XCTAssertEqual(try XCTUnwrap(snap.evidence.first { $0.metric == .hrvRMSSD }?.value), 40, accuracy: 1e-9)
        XCTAssertEqual(snap.score, 75)
    }

    func testLogDomainMADUsesOneValuePerNight() throws {
        let history = [20.0, 20, 40, 80, 80].enumerated().flatMap { index, value in
            Array(repeating: Fixture.sample(.hrvRMSSD, value, age: Double(index + 1) * 86400, night: true),
                  count: index == 0 ? 25 : 1)
        }
        let entry = Fixture.baseline(history).entry(for: .hrvRMSSD, period: .night)
        XCTAssertEqual(try XCTUnwrap(entry.center), 40, accuracy: 1e-9)
        XCTAssertEqual(entry.scale, 0.36 + (log(2) * 1.4826 - 0.36) * 5 / 14, accuracy: 1e-9)
        XCTAssertEqual(entry.days, 5)
    }

    func testSameRelativeHRVSmoothlySubstitutesWithoutDoubleCounting() throws {
        let rm = Fixture.sample(.hrvRMSSD, 40 * exp(0.36 * 1.5), night: true)
        let sd = Fixture.sample(.hrvSDNN, 45 * exp(0.30 * 1.5), night: true)
        let low = Fixture.sample(.hrvSDNN, 7, night: true)
        let pulse = Fixture.sample(.heartRate, 75, night: true)
        let both = Fixture.assess([rm, low, pulse])
        XCTAssertEqual(both.subscores, Fixture.assess([rm, pulse]).subscores)
        XCTAssertEqual(both.score, Fixture.assess([sd, pulse]).score)
        XCTAssertFalse(both.evidence.contains { $0.dimension == .nightVitals && $0.metric == .hrvSDNN })
        let invalid = Fixture.sample(.hrvRMSSD, 0, night: true)
        let old = Fixture.sample(.hrvRMSSD, 80, age: 90000, night: true)
        let fallback = Fixture.assess([invalid, old, sd, pulse])
        XCTAssertEqual(fallback.score, both.score)
        XCTAssertEqual(fallback.evidence.first { $0.dimension == .nightVitals && $0.metric.isHRV }?.metric, .hrvSDNN)
    }

    func testCrossMidnightSameWakeDayAndScoredNightExcludedFromHistory() throws {
        let day = Fixture.calendar.startOfDay(for: Fixture.now)
        let before = MetricSample(.heartRate, 40, at: day.addingTimeInterval(-3600), period: .night)
        let after = MetricSample(.heartRate, 80, at: day.addingTimeInterval(3600), period: .night)
        let prior = (1...14).map { Fixture.sample(.heartRate, 60, age: Double($0) * 86400, night: true) }
        let snap = Fixture.assess([before, after] + prior, history: prior + [before, after])
        let heart = try XCTUnwrap(snap.evidence.first { $0.metric == .heartRate && $0.dimension == .nightVitals })
        XCTAssertEqual(heart.baselineDays, 14)
        XCTAssertEqual(heart.value, 60)
        XCTAssertEqual(heart.sampleCount, 2)
        XCTAssertEqual(heart.deviation, 0)
    }

    func testDaytimeVitalsCannotEnterNightBaselineOrScore() throws {
        let history = Fixture.history(5, metric: .respiratoryRate, value: 15.5) +
            (1...10).map { Fixture.sample(.respiratoryRate, 30, age: Double($0) * 86400) }
        let readings = [Fixture.sample(.heartRate, 61, night: true), Fixture.sample(.respiratoryRate, 40),
                        Fixture.sample(.respiratoryRate, 15.5, night: true)]
        let snap = Fixture.assess(readings, history: history)
        let respiratory = try XCTUnwrap(snap.evidence.first { $0.metric == .respiratoryRate })
        XCTAssertEqual(respiratory.baselineDays, 5)
        XCTAssertEqual(respiratory.baseline.center, 15.5)
        XCTAssertEqual(respiratory.value, 15.5)
        XCTAssertEqual(respiratory.sampleCount, 1)
        XCTAssertEqual(snap.score, 75)
    }

    func testDailyRestingUsesSourceDayAndExcludesItFromBaseline() throws {
        func at(_ hours: Double, _ value: Double) -> MetricSample {
            Fixture.sample(.restingHeartRate, value, age: hours * 3600)
        }
        let prior = (2...7).map { at(Double(24 * $0), 65) }
        let sameDay = Fixture.assess([at(8, 65)])
        XCTAssertEqual(sameDay.subscores[.nightVitals], 75)
        XCTAssertEqual(sameDay.evidence.first { $0.metric == .restingHeartRate }?.freshness, .daily)
        // The fixture is noon. At 06:00 this sample is 30 hours old.
        let recent = at(36, 80)
        let all = prior + [recent]
        let snap = Fixture.assess(all, history: all)
        let resting = try XCTUnwrap(snap.evidence.first { $0.metric == .restingHeartRate })
        XCTAssertEqual(resting.baselineDays, 6)
        XCTAssertEqual(resting.baseline.center, 65)
        XCTAssertEqual(resting.influence, 0.5, accuracy: 1e-9)
        XCTAssertEqual(resting.sampledAt, recent.sampledAt)
        XCTAssertNil(Fixture.assess([at(42, 65)]).score)
        XCTAssertNil(Fixture.assess([at(1, 65)]).score)
        let midnight = Fixture.calendar.startOfDay(for: Fixture.now)
        let daily = MetricSample(.restingHeartRate, 70, at: midnight, referenceDate: midnight.addingTimeInterval(-86400))
        let preferred = Fixture.assess([daily, at(8, 72)], history: prior + [daily])
        let selected = try XCTUnwrap(preferred.evidence.first { $0.metric == .restingHeartRate })
        XCTAssertEqual(selected.value, 72)
        XCTAssertEqual(selected.sampleCount, 1)
    }

    func testAbsoluteOxygenPenaltyRequiresRepeatedLowReadings() throws {
        let history = Fixture.history(14, metric: .oxygenPercent, value: 90)
        let pulse = Fixture.sample(.heartRate, 61, night: true)
        let samples = (0..<3).map { Fixture.sample(.oxygenPercent, 90, age: Double(300 * $0), night: true) }
        for readings in [Array(samples.prefix(2)), Array(repeating: samples[0], count: 5)] {
            let result = Fixture.assess([pulse] + readings, history: history)
            XCTAssertEqual(result.score, 75)
            XCTAssertFalse(result.nightGate.isActive)
        }
        let result = Fixture.assess([pulse] + samples, history: history)
        XCTAssertEqual(result.nightGate.activeMetrics, [.oxygenPercent])
        XCTAssertLessThan(try XCTUnwrap(result.score), 75)
    }

    func testRewardLimitsForSleepAndLowPulse() throws {
        func sleep(_ duration: Double) -> Int? { Fixture.assess([Fixture.sample(.sleepMinutes, duration, night: true)]).score }
        XCTAssertEqual(sleep(540), sleep(650))
        XCTAssertEqual(Fixture.assess([Fixture.sample(.restingHeartRate, 41, age: 21600)]).score, 75)
        let moderate = Fixture.assess([Fixture.sample(.restingHeartRate, 53, age: 21600)])
        XCTAssertGreaterThan(try XCTUnwrap(moderate.score), 75)
    }
}
