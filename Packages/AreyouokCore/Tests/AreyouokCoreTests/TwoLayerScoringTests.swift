import XCTest
@testable import AreyouokCore

final class TwoLayerScoringTests: XCTestCase {
    func testFourteenDayReplayAgainstThreeDimensionEngine() throws {
        // Compiled 46cad1e against the same TwoLayerReplayFixture and UTC calendar.
        let oldMorning = [84, 84, 84, 84, 84, 84, 91, 91, 51, 76, 84, 84, 84, 76]
        let oldAfternoon = [84, 84, 84, 84, 84, 84, 70, 70, 63, 81, 84, 84, 86, 60]
        let results = TwoLayerReplayFixture.replay()
        XCTAssertEqual(results.count, 14)
        XCTAssertEqual(results.map(\.morning.score), [84, 84, 84, 84, 84, 84, 92, 92, 58, 42, 84, 84, 84, 42])
        XCTAssertEqual(results.map(\.afternoon.score), [84, 84, 84, 84, 84, 84, 74, 74, 73, 48, 84, 84, 99, 24])
        for day in results {
            XCTAssertEqual(try XCTUnwrap(day.morning.morningBase), try XCTUnwrap(day.afternoon.morningBase), accuracy: 1e-9)
            XCTAssertEqual(day.morning.intradayDelta, 0)
        }
        XCTAssertEqual(results.prefix(6).map(\.afternoon.score), Array(oldAfternoon.prefix(6)))
        XCTAssertGreaterThan(try XCTUnwrap(results[6].morning.score), oldMorning[6])
        XCTAssertTrue((72...76).contains(try XCTUnwrap(results[6].afternoon.score)))
        XCTAssertTrue((70...73).contains(try XCTUnwrap(results[8].afternoon.score)))
        XCTAssertGreaterThan(try XCTUnwrap(results[8].afternoon.score), oldAfternoon[8])
        XCTAssertEqual(results[8].afternoon.level, .good)
        let gated = results[9].afternoon
        XCTAssertEqual(gated.nightGate.activeMetrics, [.respiratoryRate, .wristTemperature])
        XCTAssertTrue(gated.intradayPositiveCapped)
        XCTAssertGreaterThan(gated.rawIntradayDelta, 6)
        XCTAssertEqual(gated.intradayDelta, 6)
        XCTAssertLessThanOrEqual(try XCTUnwrap(gated.score), 48)
        XCTAssertLessThan(try XCTUnwrap(gated.score), oldAfternoon[9])
        XCTAssertFalse(results[13].afternoon.intradayPositiveCapped)
        XCTAssertEqual(results[13].afternoon.intradayDelta, -18, accuracy: 1e-9)

        let fallback = results[3].afternoon.evidence.filter { $0.metric.isHRV && $0.influence > 0 }
        XCTAssertEqual(fallback.map(\.metric), [.hrvSDNN, .hrvSDNN])
        XCTAssertEqual(fallback.map(\.dimension), [.nightVitals, .daytime])
        XCTAssertEqual(fallback.map(\.hrvWindowCount), [96, 13])
        XCTAssertEqual(results[10].afternoon.morningSource, .nightVitals)
        XCTAssertNil(results[10].afternoon.subscores[.sleep])
        XCTAssertEqual(results[11].afternoon.intradayDelta, 0)
        XCTAssertFalse(results[11].afternoon.hasIntradayEvidence)
        XCTAssertEqual(LocalAdvisor.advice(for: results[12].afternoon), SafetyGuardrail.alert(for: .unwell))
    }

    func testFourIndependentHRVBaselinesAndSmoothDaytimeHandoff() throws {
        let metrics: [(Metric, Double, Bool)] = [(.hrvRMSSD, 40, false), (.hrvSDNN, 80, false),
                                                  (.hrvRMSSD, 65, true), (.hrvSDNN, 90, true)]
        let history = (1...14).flatMap { day in
            metrics.map { Fixture.sample($0.0, $0.1, age: Double(day) * 86400, night: $0.2) }
        }
        let baseline = Fixture.baseline(history)
        for (metric, value, night) in metrics {
            let period: SamplePeriod = night ? .night : .daytime
            let entry = baseline.entry(for: metric, period: period)
            XCTAssertEqual(try XCTUnwrap(entry.center), value, accuracy: 1e-9)
            XCTAssertEqual(entry.days, 14)
            let high = try XCTUnwrap(baseline.deviation(for: metric, value: value * 1.1, period: period))
            let low = try XCTUnwrap(baseline.deviation(for: metric, value: value / 1.1, period: period))
            XCTAssertEqual(high, -low, accuracy: 1e-9)
        }

        let sdnn = Fixture.sample(.hrvSDNN, 80 * exp(-0.45))
        func evaluate(age: Double) -> VitalitySnapshot {
            Fixture.assess([Fixture.sample(.hrvRMSSD, 40 * exp(0.50), age: age), sdnn], history: history)
        }
        let atHour = evaluate(age: 3600)
        XCTAssertEqual(atHour.evidence.filter { $0.dimension == .daytime && $0.metric.isHRV }.map(\.metric), [.hrvRMSSD])
        XCTAssertEqual(atHour.intradayDelta, 6, accuracy: 1e-9)
        XCTAssertEqual(evaluate(age: 3601).intradayDelta, 6, accuracy: 0.002)
        let midway = evaluate(age: 9000)
        XCTAssertEqual(midway.evidence.filter { $0.dimension == .daytime && $0.metric.isHRV }.map(\.metric), [.hrvRMSSD, .hrvSDNN])
        XCTAssertEqual(midway.intradayDelta, -2, accuracy: 1e-9)
        XCTAssertEqual(evaluate(age: 14399).intradayDelta, -10, accuracy: 0.002)
        XCTAssertEqual(evaluate(age: 14400).intradayDelta, Fixture.assess([sdnn], history: history).intradayDelta)
    }

    func testDaytimeHRVUsesOneVotePerFiveMinuteSlot() throws {
        let outliers = Array(repeating: Fixture.sample(.hrvRMSSD, 200), count: 100)
        let ordinary = [300.0, 600, 900].map { Fixture.sample(.hrvRMSSD, 40, age: $0) }
        let outside = Fixture.sample(.hrvRMSSD, 3, age: 3601)
        let snapshot = Fixture.assess(outliers + ordinary + [outside])
        let hrv = try XCTUnwrap(snapshot.evidence.first { $0.metric == .hrvRMSSD && $0.dimension == .daytime })
        XCTAssertEqual(hrv.hrvWindowCount, 4)
        XCTAssertEqual(hrv.sampleCount, 103)
        XCTAssertEqual(try XCTUnwrap(hrv.value), 40, accuracy: 1e-9)
        XCTAssertEqual(snapshot.intradayDelta, 0, accuracy: 1e-9)
    }

    func testReferenceWindowAcrossMidnightDoesNotTrainOnItsOwnSamples() throws {
        let midnight = Fixture.calendar.startOfDay(for: Fixture.now)
        let now = midnight.addingTimeInterval(10 * 60)
        let history = (2...15).map { day in
            MetricSample(.heartRate, 75, at: midnight.addingTimeInterval(-Double(day) * 86400 + 600))
        }
        let data = history + [-1200.0, -600, 300].map {
            MetricSample(.heartRate, 110, at: midnight.addingTimeInterval($0))
        } + [MetricSample(.heartRate, 200, at: midnight.addingTimeInterval(-3 * 3600))]
        let baseline = PersonalBaselineEngine().build(history: data, at: now, calendar: Fixture.calendar)
        let snapshot = LocalVitalityEngine.assess(.init(samples: data), baseline: baseline, at: now, calendar: Fixture.calendar)
        let pulse = try XCTUnwrap(snapshot.evidence.first { $0.dimension == .daytime && $0.metric == .heartRate })
        XCTAssertEqual(pulse.value, 110)
        XCTAssertEqual(pulse.sampleCount, 3)
        XCTAssertEqual(pulse.baselineDays, 14)
        XCTAssertEqual(pulse.baseline.center, 75)
    }

    func testMorningBaseUsesOnlyMainSleepAndRestingPulseAvailableAtWake() throws {
        let noon = Fixture.now
        let wake = noon.addingTimeInterval(-5 * 3600)
        let main = DateInterval(start: wake.addingTimeInterval(-8 * 3600), end: wake)
        let samples = [MetricSample(.sleepMinutes, 450, at: wake, period: .night, referenceDate: wake),
                       MetricSample(.heartRate, 61, at: main.start.addingTimeInterval(300), period: .night, referenceDate: wake),
                       MetricSample(.heartRate, 150, at: main.start.addingTimeInterval(-300), period: .night, referenceDate: wake),
                       MetricSample(.heartRate, 150, at: wake.addingTimeInterval(300), period: .night, referenceDate: wake),
                       MetricSample(.hrvRMSSD, 2, at: main.start.addingTimeInterval(300)),
                       MetricSample(.restingHeartRate, 65, at: wake.addingTimeInterval(-25 * 3600)),
                       MetricSample(.restingHeartRate, 100, at: noon)]
        let baseline = Fixture.baseline()
        func at(_ date: Date) -> VitalitySnapshot {
            LocalVitalityEngine.assess(.init(samples: samples, mainSleep: main), baseline: baseline,
                                       at: date, calendar: Fixture.calendar)
        }
        let morning = at(wake), afternoon = at(noon)
        XCTAssertEqual(morning.morningBase, 84)
        XCTAssertEqual(afternoon.morningBase, morning.morningBase)
        XCTAssertEqual(afternoon.evidence.first { $0.metric == .restingHeartRate }?.value, 65)
        XCTAssertEqual(afternoon.evidence.first { $0.dimension == .nightVitals && $0.metric == .heartRate }?.sampleCount, 1)
        XCTAssertFalse(afternoon.hasIntradayEvidence)
    }

    func testQuickCheckUsesTrendAndStabilityWithinItsOwnLimits() throws {
        func check(mean: Double, sd: Double, change: Double) throws -> VitalitySnapshot {
            let check = try XCTUnwrap(QuickCheckSummary(at: Fixture.now, meanBPM: mean, peakBPM: mean + 10,
                                                       standardDeviationBPM: sd, changeBPM: change))
            return Fixture.assess(check: check)
        }
        XCTAssertEqual(try check(mean: 75, sd: 3, change: -6).intradayDelta, 6, accuracy: 1e-9)
        XCTAssertEqual(try check(mean: 75, sd: 8, change: -6).intradayDelta, 0, accuracy: 1e-9)
        XCTAssertEqual(try check(mean: 130, sd: 3, change: 0).intradayDelta, -7, accuracy: 1e-9)
        XCTAssertEqual(try check(mean: 130, sd: 3, change: -6).intradayDelta, -3.5, accuracy: 1e-9)
    }

    func testNapBonusFadesWithoutChangingMorningBase() throws {
        let now = Fixture.now
        let sleep = Fixture.sample(.sleepMinutes, 450, age: 6 * 3600, night: true)
        func assess(age: Double) throws -> VitalitySnapshot {
            let end = now.addingTimeInterval(-age)
            let nap = try XCTUnwrap(NapSummary(interval: DateInterval(start: end.addingTimeInterval(-2400), end: end),
                                               asleepMinutes: 40))
            return LocalVitalityEngine.assess(.init(samples: [sleep], nap: nap), baseline: Fixture.baseline(),
                                             at: now, calendar: Fixture.calendar)
        }
        XCTAssertEqual(try assess(age: 0).morningBase, 84)
        XCTAssertEqual(try assess(age: 0).napPoints, 4)
        XCTAssertEqual(try assess(age: 3600).napPoints, 2.4, accuracy: 1e-9)
        XCTAssertEqual(try assess(age: 14400).intradayDelta, 0)
        XCTAssertEqual(try assess(age: 14400).score, 84)
    }
}
