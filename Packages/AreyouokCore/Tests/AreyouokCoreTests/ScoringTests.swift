import XCTest
@testable import AreyouokCore

final class ScoringTests: XCTestCase {
    func testAdverseDirectionsForSleepPulseRespirationAndTemperature() {
        for (metric, value) in [(Metric.awakeMinutes, 32.0), (.restingHeartRate, 73)] {
            XCTAssertLessThan(Fixture.assess([Fixture.sample(metric, value, age: 21600, night: true)]).score ?? 100, 75)
        }
        let pulse = Fixture.sample(.heartRate, 61, night: true)
        let history = Fixture.history(14, metric: .wristTemperature, value: 35)
        for (metric, value) in [(Metric.respiratoryRate, 12.5), (.wristTemperature, 34.8), (.wristTemperature, 35.2)] {
            let snapshot = Fixture.assess([pulse, Fixture.sample(metric, value, night: true)], history: history)
            XCTAssertLessThan(snapshot.score ?? 100, 75)
            XCTAssertFalse(snapshot.nightGate.isActive)
        }
    }

    func testFreshnessBoundaries() {
        for (age, expected): (Double, Freshness) in [(0, .realtime), (900, .realtime), (901, .recent),
                                                       (3600, .recent), (3601, .stale), (-1, .missing)] {
            XCTAssertEqual(Freshness.classify(Fixture.sample(.heartRate, 75, age: age),
                                              at: Fixture.now, calendar: Fixture.calendar), expected)
        }
        XCTAssertEqual(Freshness.classify(nil, at: Fixture.now, calendar: Fixture.calendar), .missing)
        for (age, weight) in [(-1.0, 0.0), (0, 1), (900, 1), (2250, 0.8), (3600, 0.6), (9000, 0.3), (14400, 0), (14401, 0)] {
            XCTAssertEqual(Freshness.daytimeWeight(age: age), weight, accuracy: 1e-10)
        }
    }

    func testNightSamplesAndOlderNights() {
        let current = Fixture.sample(.sleepMinutes, 450, age: 7200, night: true)
        let old = Fixture.sample(.sleepMinutes, 100, age: 90000, night: true)
        XCTAssertEqual(Fixture.assess([current, old]).evidence.first?.freshness, .overnight)
        XCTAssertEqual(Fixture.assess([current, old]).score, 75)
        XCTAssertNil(Fixture.assess([old]).score)
        XCTAssertEqual(Fixture.assess([old]).evidence.first?.freshness, .stale)
    }

    func testEmptyInputHasNoScoreOrLevel() {
        let result = Fixture.assess()
        XCTAssertNil(result.score)
        XCTAssertNil(result.level)
        XCTAssertTrue(result.subscores.isEmpty)
        XCTAssertTrue(result.evidence.allSatisfy { $0.freshness == .missing && $0.sampleCount == 0 })
    }

    func testWeightedScoreAndMissingDimensionRenormalization() throws {
        let sleep = Fixture.sample(.sleepMinutes, 390, age: 21600, night: true)
        let nightPulse = Fixture.sample(.heartRate, 61, age: 21600, night: true)
        let pulse = Fixture.sample(.heartRate, 75)
        let result = Fixture.assess([sleep, nightPulse, pulse])
        XCTAssertEqual(try XCTUnwrap(result.subscores[.sleep]), 70.58824, accuracy: 0.0001)
        XCTAssertEqual(result.subscores[.nightVitals], 75)
        XCTAssertEqual(result.subscores[.daytime], 75)
        XCTAssertEqual(result.score, 74)
        let weights: [AreyouokCore.Dimension: Double] = [.nightVitals: 0.48, .sleep: 0.32, .daytime: 0.20]
        for (dimension, expected) in weights {
            XCTAssertEqual(try XCTUnwrap(result.effectiveWeights[dimension]), expected, accuracy: 1e-10)
        }
        let morning = Fixture.assess([sleep, nightPulse])
        XCTAssertEqual(try XCTUnwrap(morning.effectiveWeights[.nightVitals]), 0.6, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(morning.effectiveWeights[.sleep]), 0.4, accuracy: 1e-10)
        XCTAssertEqual(morning.effectiveWeights[.daytime], 0)
        XCTAssertEqual(Fixture.assess([sleep]).score, 71)
        XCTAssertEqual(Fixture.assess([nightPulse]).score, 75)
        XCTAssertEqual(Fixture.assess([pulse]).score, 75)
        XCTAssertEqual(Fixture.assess([pulse]).effectiveWeights[.daytime], 1)
        XCTAssertTrue(Fixture.assess([pulse]).isLowConfidence)
        XCTAssertEqual(result.keyDrivers.map(\.metric), [.sleepMinutes])
    }

    func testDaytimeInfluenceFadesSmoothlyAndExpires() throws {
        let sleep = Fixture.sample(.sleepMinutes, 450, age: 21600, night: true)
        func result(_ age: Double) -> VitalitySnapshot {
            Fixture.assess([sleep, Fixture.sample(.heartRate, 150, age: age),
                            Fixture.sample(.heartRate, 150, age: age + 300)])
        }
        XCTAssertLessThan(try XCTUnwrap(result(0).score), try XCTUnwrap(result(3600).score))
        XCTAssertEqual(result(3600).score, result(3601).score)
        XCTAssertEqual(result(14399).score, result(14400).score)
        XCTAssertNil(result(14400).subscores[.daytime])
        XCTAssertEqual(result(14400).subscores, [.sleep: 75])
        XCTAssertNil(Fixture.assess([Fixture.sample(.heartRate, 150, age: 14400)]).score)
    }

    func testOlderDaytimeEvidenceCarriesLessWeightWithinDimension() throws {
        let pulse = Fixture.sample(.heartRate, 75)
        func score(_ age: Double) throws -> Int {
            try XCTUnwrap(Fixture.assess([pulse, Fixture.sample(.hrvSDNN, 15, age: age),
                                         Fixture.sample(.hrvSDNN, 15, age: age + 300)]).score)
        }
        XCTAssertGreaterThan(try score(3600), try score(0))
        XCTAssertEqual(try score(14400), 75)
    }

    func testOnlyDistinctMarkedNightAnomaliesCompound() throws {
        let history = Fixture.history(14, metric: .wristTemperature, value: 35)
        func snapshot(_ pairs: [(Metric, Double)]) -> VitalitySnapshot {
            let pulse = Fixture.sample(.heartRate, 61, night: true)
            return Fixture.assess([pulse] + pairs.map { Fixture.sample($0.0, $0.1, night: true) }, history: history)
        }
        let single = snapshot([(.respiratoryRate, 21.5)])
        let both = snapshot([(.respiratoryRate, 21.5), (.wristTemperature, 35.375)])
        XCTAssertEqual(single.nightGate.activeMetrics, [.respiratoryRate])
        XCTAssertFalse(single.nightGate.isActive)
        XCTAssertEqual(single.nightGate.concurrentLoss, 0)
        XCTAssertEqual(both.nightGate.activeMetrics, [.respiratoryRate, .wristTemperature])
        XCTAssertEqual(both.nightGate.concurrentLoss, 8, accuracy: 1e-8)
        XCTAssertEqual(both.nightGate.loss, single.nightGate.loss + 32 + 8, accuracy: 1e-8)
        XCTAssertFalse(snapshot([(.heartRate, 85), (.restingHeartRate, 89)]).nightGate.isActive)
        XCTAssertEqual(snapshot([(.respiratoryRate, 17.5), (.wristTemperature, 35.125)]).nightGate.loss, 0)
    }

    func testDaytimeWindowSuppressesSingleSpikeAndOrderingIsStable() throws {
        let samples = [Fixture.sample(.heartRate, 75, age: 600), Fixture.sample(.heartRate, 75, age: 300), Fixture.sample(.heartRate, 170),
                       Fixture.sample(.heartRate, .nan), Fixture.sample(.heartRate, 60, age: -10)]
        let result = Fixture.assess(samples)
        XCTAssertTrue((71...75).contains(try XCTUnwrap(result.score)))
        let evidence = try XCTUnwrap(result.evidence.first { $0.dimension == .daytime && $0.metric == .heartRate })
        XCTAssertEqual(evidence.windowCount, 3)
        XCTAssertTrue(evidence.isSpikeSuppressed)
        XCTAssertEqual(Fixture.assess(samples.reversed()).score, result.score)
    }

    func testNightAndDayPulseCanBothContribute() throws {
        let samples = [Fixture.sample(.heartRate, 61, age: 3600, night: true), Fixture.sample(.heartRate, 90)]
        let snapshot = Fixture.assess(samples)
        XCTAssertEqual(snapshot.subscores[.nightVitals], 75)
        XCTAssertLessThan(try XCTUnwrap(snapshot.subscores[.daytime]), 75)
    }

    func testTemperatureCannotScoreWithoutHistory() {
        let temp = Fixture.sample(.wristTemperature, 34.5, night: true)
        let pulse = Fixture.sample(.heartRate, 61, night: true)
        let missing = Fixture.assess([pulse, temp])
        XCTAssertEqual(missing.evidence.first { $0.metric == .wristTemperature }?.impact, .unavailable)
        let available = Fixture.assess([pulse, temp], history: Fixture.history(5, metric: .wristTemperature, value: 34.5))
        XCTAssertEqual(available.evidence.first { $0.metric == .wristTemperature }?.impact, .neutral)
        XCTAssertEqual(available.score, 75)
        XCTAssertNil(Fixture.assess([temp], history: Fixture.history(5, metric: .wristTemperature, value: 34.5)).score)
    }

    func testBreathingCheckAtTwoHours() {
        XCTAssertTrue(Fixture.assess().suggestsBreathingCheck)
        XCTAssertFalse(Fixture.assess([Fixture.sample(.hrvSDNN, 45, age: 7200)]).suggestsBreathingCheck)
        XCTAssertTrue(Fixture.assess([Fixture.sample(.hrvSDNN, 45, age: 7201)]).suggestsBreathingCheck)
        XCTAssertFalse(Fixture.assess([Fixture.sample(.hrvRMSSD, 40, age: 7200, night: true)]).suggestsBreathingCheck)
    }

    func testQuickCheckCompetesWithPulseByTimestamp() throws {
        let check = try XCTUnwrap(QuickCheckSummary(at: Fixture.now, meanBPM: 90, peakBPM: 96,
                                                    standardDeviationBPM: 3, changeBPM: -2))
        let latestCheck = Fixture.assess([Fixture.sample(.heartRate, 75, age: 30)], check: check)
        XCTAssertEqual(latestCheck.quickCheck?.sampledAt, check.sampledAt)
        XCTAssertEqual(latestCheck.evidence.filter { $0.dimension == .daytime && $0.metric == .heartRate }.map(\.source), [.quickCheck])
        let olderCheck = try XCTUnwrap(QuickCheckSummary(at: Fixture.now.addingTimeInterval(-30), meanBPM: 90, peakBPM: 96,
                                                         standardDeviationBPM: 3, changeBPM: -2))
        XCTAssertNil(Fixture.assess([Fixture.sample(.heartRate, 75)], check: olderCheck).quickCheck)
        XCTAssertNil(QuickCheckSummary(at: Fixture.now, meanBPM: 90, peakBPM: 85, standardDeviationBPM: 3, changeBPM: 0))
        XCTAssertNil(SleepStages(coreMinutes: 200, deepMinutes: -1, remMinutes: 40))
    }

    func testLevelBoundariesAndClampedScore() {
        for (score, level): (Int, VitalityLevel) in [(0,.rest),(39,.rest),(40,.moderate),(64,.moderate),
                                                     (65,.good),(84,.good),(85,.peak),(100,.peak)] {
            XCTAssertEqual(VitalityLevel(score: score), level)
        }
        for (value, score) in [(300.0, 15), (1.0, 75)] {
            let samples = [0.0, 300].map { Fixture.sample(.heartRate, value, age: $0) }
            XCTAssertEqual(Fixture.assess(samples).score, score)
        }
    }
}
