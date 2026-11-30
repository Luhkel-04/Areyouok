import XCTest
@testable import AreyouokCore

final class ScoringTests: XCTestCase {
    func testAdverseDirectionsForSleepPulseRespirationAndTemperature() {
        for (metric, value) in [(Metric.awakeMinutes, 32.0), (.restingHeartRate, 73), (.respiratoryRate, 13.5)] {
            XCTAssertEqual(Fixture.assess([Fixture.sample(metric, value, night: true)]).score, 79)
        }
        let history = Fixture.history(14, metric: .wristTemperature, value: 35)
        for value in [34.875, 35.125] {
            XCTAssertEqual(Fixture.assess([Fixture.sample(.wristTemperature, value, night: true)], history: history).score, 79)
        }
    }

    func testFreshnessBoundaries() {
        for (age, expected): (Double, Freshness) in [(0, .realtime), (300, .realtime), (301, .recent),
                                                       (3600, .recent), (3601, .stale), (-1, .missing)] {
            XCTAssertEqual(Freshness.classify(Fixture.sample(.heartRate, 75, age: age),
                                              at: Fixture.now, calendar: Fixture.calendar), expected)
        }
        XCTAssertEqual(Freshness.classify(nil, at: Fixture.now, calendar: Fixture.calendar), .missing)
    }

    func testNightSamplesAndOlderNights() {
        let current = Fixture.sample(.sleepMinutes, 450, age: 7200, night: true)
        let old = Fixture.sample(.sleepMinutes, 100, age: 90000, night: true)
        XCTAssertEqual(Fixture.assess([current, old]).evidence.first?.freshness, .overnight)
        XCTAssertEqual(Fixture.assess([current, old]).score, 84)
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
        let sleep = Fixture.sample(.sleepMinutes, 390, night: true)
        let oxygen = Fixture.sample(.oxygenPercent, 94, night: true)
        let pulse = Fixture.sample(.heartRate, 75)
        let result = Fixture.assess([sleep, oxygen, pulse])
        XCTAssertEqual(try XCTUnwrap(result.subscores[.sleep]), 79.05882, accuracy: 0.0001)
        XCTAssertEqual(result.subscores[.sleep], result.subscores[.nightVitals])
        XCTAssertEqual(result.subscores[.daytime], 84)
        XCTAssertEqual(result.score, 81)
        XCTAssertEqual(Fixture.assess([sleep, oxygen]).score, 79)
        XCTAssertEqual(Fixture.assess([oxygen]).score, 79)
        XCTAssertEqual(Set(result.keyDrivers.map(\.metric)), [.oxygenPercent, .sleepMinutes])
    }

    func testDaytimeInfluenceFadesSmoothlyAndExpires() throws {
        let sleep = Fixture.sample(.sleepMinutes, 450, night: true)
        func result(_ age: Double) -> VitalitySnapshot { Fixture.assess([sleep, Fixture.sample(.heartRate, 150, age: age)]) }
        XCTAssertLessThan(try XCTUnwrap(result(0).score), try XCTUnwrap(result(3600).score))
        XCTAssertEqual(result(3600).score, result(3601).score)
        XCTAssertEqual(result(21599).score, result(21600).score)
        XCTAssertEqual(result(21600).subscores, [.sleep: 84])
        XCTAssertNil(Fixture.assess([Fixture.sample(.heartRate, 150, age: 21600)]).score)
    }

    func testOlderDaytimeEvidenceCarriesLessWeightWithinDimension() throws {
        let pulse = Fixture.sample(.heartRate, 75)
        func score(_ age: Double) throws -> Int {
            try XCTUnwrap(Fixture.assess([pulse, Fixture.sample(.hrvSDNN, 15, age: age)]).score)
        }
        XCTAssertGreaterThan(try score(3600), try score(0))
        XCTAssertEqual(try score(21600), 84)
    }

    func testOnlyDistinctMarkedNightAnomaliesCompound() throws {
        let history = Fixture.history(14, metric: .wristTemperature, value: 35)
        func sub(_ pairs: [(Metric, Double)]) throws -> Double {
            try XCTUnwrap(Fixture.assess(pairs.map { Fixture.sample($0.0, $0.1, night: true) }, history: history).subscores[.nightVitals])
        }
        let single = try sub([(.respiratoryRate, 21.5)])
        XCTAssertEqual(try sub([(.respiratoryRate, 21.5), (.wristTemperature, 35.375)]), single - 2, accuracy: 1e-8)
        XCTAssertEqual(try sub([(.heartRate, 85), (.restingHeartRate, 89)]), single, accuracy: 1e-8)
        XCTAssertEqual(try sub([(.respiratoryRate, 17.5), (.wristTemperature, 35.125)]),
                       try sub([(.respiratoryRate, 17.5)]), accuracy: 1e-8)
    }

    func testLatestValidDaytimeSampleWinsAndOrderingIsStable() {
        let samples = [Fixture.sample(.heartRate, 80, age: 100), Fixture.sample(.heartRate, 105),
                       Fixture.sample(.heartRate, .nan), Fixture.sample(.heartRate, 60, age: -10)]
        let result = Fixture.assess(samples)
        XCTAssertEqual(result.score, 54)
        XCTAssertEqual(Fixture.assess(samples.reversed()).score, result.score)
    }

    func testNightAndDayPulseCanBothContribute() throws {
        let samples = [Fixture.sample(.heartRate, 61, age: 3600, night: true), Fixture.sample(.heartRate, 90)]
        let scores = Fixture.assess(samples).subscores
        XCTAssertEqual(scores[.nightVitals], 84)
        XCTAssertEqual(try XCTUnwrap(scores[.daytime]), 79.05882, accuracy: 0.0001)
    }

    func testTemperatureCannotScoreWithoutHistory() {
        let temp = Fixture.sample(.wristTemperature, 34.5, night: true)
        XCTAssertNil(Fixture.assess([temp]).score)
        XCTAssertEqual(Fixture.assess([temp], history: Fixture.history(5, metric: .wristTemperature, value: 34.5)).score, 84)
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
        XCTAssertEqual(Fixture.assess([Fixture.sample(.heartRate, 75, age: 30)], check: check).score, 79)
        XCTAssertNil(QuickCheckSummary(at: Fixture.now, meanBPM: 90, peakBPM: 85, standardDeviationBPM: 3, changeBPM: 0))
        XCTAssertNil(SleepStages(coreMinutes: 200, deepMinutes: -1, remMinutes: 40))
    }

    func testLevelBoundariesAndClampedScore() {
        for (score, level): (Int, VitalityLevel) in [(0,.rest),(39,.rest),(40,.moderate),(64,.moderate),
                                                     (65,.good),(84,.good),(85,.peak),(100,.peak)] {
            XCTAssertEqual(VitalityLevel(score: score), level)
        }
        XCTAssertEqual(Fixture.assess([Fixture.sample(.heartRate, 300)]).score, 2)
    }
}
