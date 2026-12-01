import XCTest
@testable import AreyouokCore

final class AdaptiveScoringTests: XCTestCase {
    func testFourteenDayReplayWithMissingAndExpiredInputs() throws {
        let results = TwoLayerReplayFixture.replay()
        XCTAssertEqual(results.count, 14)
        // ADR-015 totals from the same fixture, independently compiled and replayed.
        let legacyAfternoon = [84, 84, 84, 84, 84, 84, 74, 74, 73, 48, 84, 84, 99, 24]
        XCTAssertEqual(results.map { $0.afternoon.score },
                       [75, 75, 75, 75, 75, 75, 62, 62, 69, 33, 75, 75, 84, 24])
        let normalToLoadGap = try XCTUnwrap(results[0].afternoon.score) - XCTUnwrap(results[6].afternoon.score)
        XCTAssertGreaterThan(normalToLoadGap, legacyAfternoon[0] - legacyAfternoon[6])
        for day in results {
            XCTAssertEqual(day.morning.subscores[.sleep], day.afternoon.subscores[.sleep])
            XCTAssertEqual(day.morning.subscores[.nightVitals], day.afternoon.subscores[.nightVitals])
            XCTAssertEqual(day.morning.effectiveWeights[.daytime], 0)
            XCTAssertEqual(day.afternoon.effectiveWeights.values.reduce(0, +), 1, accuracy: 1e-9)
        }
        for day in results.prefix(6) {
            XCTAssertTrue((73...77).contains(try XCTUnwrap(day.morning.score)))
            XCTAssertTrue((73...77).contains(try XCTUnwrap(day.afternoon.score)))
            XCTAssertTrue(day.afternoon.subscores.values.allSatisfy { (73...77).contains($0) })
            XCTAssertEqual(try XCTUnwrap(day.afternoon.effectiveWeights[.daytime]), 0.20, accuracy: 1e-9)
        }
        XCTAssertGreaterThan(try XCTUnwrap(results[6].morning.score), 85)
        XCTAssertLessThan(try XCTUnwrap(results[6].afternoon.score), try XCTUnwrap(results[6].morning.score))
        XCTAssertGreaterThan(try XCTUnwrap(results[8].afternoon.score), try XCTUnwrap(results[8].morning.score))

        let gated = results[9]
        XCTAssertEqual(gated.afternoon.nightGate.activeMetrics, [.respiratoryRate, .wristTemperature])
        XCTAssertTrue(gated.afternoon.nightGate.isActive)
        XCTAssertEqual(gated.afternoon.score, gated.morning.score)
        XCTAssertEqual(try XCTUnwrap(gated.afternoon.effectiveWeights[.daytime]), 0.20, accuracy: 1e-9)
        let gatedLoad = results[13]
        XCTAssertLessThan(try XCTUnwrap(gatedLoad.afternoon.score), try XCTUnwrap(gatedLoad.morning.score))
        XCTAssertEqual(try XCTUnwrap(gatedLoad.afternoon.effectiveWeights[.daytime]), 0.35, accuracy: 1e-9)

        let fallback = results[3].afternoon.evidence.filter { $0.metric.isHRV && $0.influence > 0 }
        XCTAssertEqual(fallback.map(\.metric), [.hrvSDNN, .hrvSDNN])
        XCTAssertEqual(fallback.map(\.dimension), [.nightVitals, .daytime])
        XCTAssertEqual(fallback.map(\.hrvWindowCount), [96, 7])
        XCTAssertNil(results[10].afternoon.subscores[.sleep])
        let expired = results[11]
        XCTAssertFalse(expired.afternoon.hasIntradayEvidence)
        XCTAssertEqual(expired.afternoon.score, expired.morning.score)
        XCTAssertEqual(try XCTUnwrap(expired.afternoon.effectiveWeights[.nightVitals]), 0.60, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(expired.afternoon.effectiveWeights[.sleep]), 0.40, accuracy: 1e-9)
        XCTAssertEqual(LocalAdvisor.advice(for: results[12].afternoon), SafetyGuardrail.alert(for: .unwell))
    }

    func testSustainedLoadAndPostNapRecoveryOnSameMorning() throws {
        let morning = TwoLayerReplayFixture.officeSnapshot(phase: .wake)
        let office = TwoLayerReplayFixture.officeSnapshot(phase: .office)
        let spike = TwoLayerReplayFixture.officeSnapshot(phase: .spike)
        let loaded = TwoLayerReplayFixture.officeSnapshot(phase: .load)
        let recovered = TwoLayerReplayFixture.officeSnapshot(phase: .nap)

        XCTAssertTrue((76...78).contains(try XCTUnwrap(morning.score)))
        XCTAssertEqual(morning.score, office.score)
        XCTAssertEqual(morning.score, spike.score)
        XCTAssertEqual(try XCTUnwrap(spike.effectiveWeights[.daytime]), 0.20, accuracy: 1e-9)
        XCTAssertTrue(spike.evidence.contains { $0.dimension == .daytime && $0.metric == .heartRate && $0.isSpikeSuppressed })
        let drop = try XCTUnwrap(office.score) - XCTUnwrap(loaded.score)
        XCTAssertTrue((10...15).contains(drop))
        XCTAssertGreaterThan(drop, 85 - 82) // ADR-015 on this same morning and load.
        XCTAssertEqual(loaded.level, .moderate)
        XCTAssertTrue((30...42).contains(try XCTUnwrap(loaded.subscores[.daytime])))
        XCTAssertEqual(try XCTUnwrap(loaded.effectiveWeights[.daytime]), 0.35, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(loaded.effectiveWeights[.nightVitals]), 0.39, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(loaded.effectiveWeights[.sleep]), 0.26, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(recovered.score) - XCTUnwrap(loaded.score), 10)
        XCTAssertGreaterThan(try XCTUnwrap(recovered.subscores[.daytime]), 90)
        XCTAssertGreaterThan(recovered.napPoints, 0)
        XCTAssertEqual(recovered.quickCheck?.sampledAt, recovered.assessedAt)
        XCTAssertEqual(recovered.subscores[.nightVitals], morning.subscores[.nightVitals])
        XCTAssertEqual(recovered.subscores[.sleep], morning.subscores[.sleep])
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
            Fixture.assess([Fixture.sample(.hrvRMSSD, 40 * exp(0.54), age: age),
                            Fixture.sample(.hrvRMSSD, 40 * exp(0.54), age: age + 300),
                            sdnn, Fixture.sample(.hrvSDNN, sdnn.value, age: 300)], history: history)
        }
        let atHour = evaluate(age: 3600)
        XCTAssertEqual(atHour.evidence.filter { $0.dimension == .daytime && $0.metric.isHRV }.map(\.metric), [.hrvRMSSD])
        XCTAssertEqual(atHour.subscores[.daytime], 100)
        XCTAssertEqual(try XCTUnwrap(evaluate(age: 3601).subscores[.daytime]), 100, accuracy: 0.002)
        // At 127.5 minutes, RMSSD freshness and residual SDNN share are both 0.375.
        let midway = evaluate(age: 7650)
        XCTAssertEqual(midway.evidence.filter { $0.dimension == .daytime && $0.metric.isHRV }.map(\.metric), [.hrvRMSSD, .hrvSDNN])
        XCTAssertEqual(midway.subscores[.daytime], 75)
        XCTAssertLessThan(try XCTUnwrap(evaluate(age: 9000).subscores[.daytime]), 75)
        XCTAssertLessThan(try XCTUnwrap(evaluate(age: 14399).subscores[.daytime]), 20)
        XCTAssertEqual(evaluate(age: 14400).subscores[.daytime],
                       Fixture.assess([sdnn, Fixture.sample(.hrvSDNN, sdnn.value, age: 300)], history: history).subscores[.daytime])
    }

    func testDaytimeHRVUsesOneVotePerFiveMinuteSlot() throws {
        let outliers = Array(repeating: Fixture.sample(.hrvRMSSD, 200), count: 100)
        let ordinary = [300.0, 600, 900].map { Fixture.sample(.hrvRMSSD, 40, age: $0) }
        let outside = Fixture.sample(.hrvRMSSD, 3, age: 3601)
        let snapshot = Fixture.assess(outliers + ordinary + [outside])
        let hrv = try XCTUnwrap(snapshot.evidence.first { $0.metric == .hrvRMSSD && $0.dimension == .daytime })
        XCTAssertEqual(hrv.hrvWindowCount, 4)
        XCTAssertEqual(hrv.sampleCount, 103)
        let single = Fixture.assess([outliers[0]] + ordinary)
        XCTAssertEqual(hrv.value, single.evidence.first { $0.metric == .hrvRMSSD && $0.dimension == .daytime }?.value)
        XCTAssertEqual(snapshot.subscores, single.subscores)
        XCTAssertTrue(hrv.isSpikeSuppressed)
        XCTAssertLessThan(try XCTUnwrap(snapshot.subscores[.daytime]), 78)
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

    func testNightScoreUsesOnlyMainSleepAndRestingPulseAvailableAtWake() throws {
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
        XCTAssertEqual(morning.score, 75)
        XCTAssertEqual(afternoon.subscores, morning.subscores)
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
        XCTAssertEqual(try check(mean: 75, sd: 3, change: -6).subscores[.daytime], 100)
        XCTAssertEqual(try check(mean: 75, sd: 8, change: -6).subscores[.daytime], 75)
        XCTAssertEqual(try check(mean: 130, sd: 3, change: 0).subscores[.daytime], 15)
        let improved = try XCTUnwrap(check(mean: 130, sd: 3, change: -6).subscores[.daytime])
        XCTAssertTrue((15..<75).contains(improved))
    }

    func testNapBonusFadesWithoutChangingNightOrSleepScore() throws {
        let now = Fixture.now
        let sleep = Fixture.sample(.sleepMinutes, 450, age: 6 * 3600, night: true)
        func assess(age: Double) throws -> VitalitySnapshot {
            let end = now.addingTimeInterval(-age)
            let nap = try XCTUnwrap(NapSummary(interval: DateInterval(start: end.addingTimeInterval(-2400), end: end),
                                               asleepMinutes: 40))
            return LocalVitalityEngine.assess(.init(samples: [sleep], nap: nap), baseline: Fixture.baseline(),
                                             at: now, calendar: Fixture.calendar)
        }
        let fresh = try assess(age: 0), recent = try assess(age: 3600), expired = try assess(age: 14400)
        XCTAssertEqual(fresh.subscores[.sleep], 75)
        XCTAssertEqual(fresh.napPoints, 8)
        XCTAssertEqual(fresh.subscores[.daytime], 83)
        XCTAssertEqual(recent.subscores[.daytime], 83)
        XCTAssertLessThan(try XCTUnwrap(recent.effectiveWeights[.daytime]), try XCTUnwrap(fresh.effectiveWeights[.daytime]))
        XCTAssertEqual(expired.napPoints, 0)
        XCTAssertNil(expired.subscores[.daytime])
        XCTAssertEqual(expired.score, 75)
    }
}
