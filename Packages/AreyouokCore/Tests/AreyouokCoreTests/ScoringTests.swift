import XCTest
@testable import AreyouokCore

final class ScoringTests: XCTestCase {
    func testAdverseDirectionsForSleepPulseRespirationAndTemperature() {
        for (metric, value) in [(Metric.awakeMinutes, 40.0), (.restingHeartRate, 73), (.respiratoryRate, 14)] {
            XCTAssertEqual(Fixture.assess([Fixture.sample(metric, value, night: true)]).score, 80)
        }
        let history = Fixture.history(5, metric: .wristTemperature, value: 35)
        for value in [34.875, 35.125] {
            XCTAssertEqual(Fixture.assess([Fixture.sample(.wristTemperature, value, night: true)], history: history).score, 80)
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
        let lastNight = Fixture.sample(.sleepMinutes, 450, age: 7200, night: true)
        let oldNight = Fixture.sample(.sleepMinutes, 450, age: 90000, night: true)
        XCTAssertEqual(Fixture.assess([lastNight]).evidence.first?.freshness, .overnight)
        let old = Fixture.assess([oldNight])
        XCTAssertNil(old.score)
        XCTAssertEqual(old.evidence.first?.freshness, .stale)
    }
    func testEmptyInputHasNoScoreOrLevel() {
        let result = Fixture.assess()
        XCTAssertNil(result.score)
        XCTAssertNil(result.level)
        XCTAssertTrue(result.subscores.isEmpty)
        XCTAssertEqual(result.evidence.filter { $0.freshness == .missing }.count, Metric.allCases.count)
    }
    func testWeightedScoreAndMissingDimensionRenormalization() {
        // Sleep 80, night oxygen 60, daytime HR 100.
        let sleep = Fixture.sample(.sleepMinutes, 390, night: true)
        let oxygen = Fixture.sample(.oxygenPercent, 94, night: true)
        let pulse = Fixture.sample(.heartRate, 75)
        let result = Fixture.assess([sleep, oxygen, pulse])
        XCTAssertEqual(result.subscores, [.sleep: 80, .nightVitals: 60, .daytime: 100])
        XCTAssertEqual(result.score, 79)
        XCTAssertEqual(Fixture.assess([sleep, oxygen]).score, 70)
        XCTAssertEqual(Fixture.assess([oxygen]).score, 60)
        XCTAssertEqual(result.keyDrivers.map(\.metric), [.oxygenPercent, .sleepMinutes])
    }
    func testDaytimeInfluenceFadesSmoothlyAndExpires() {
        let sleep = Fixture.sample(.sleepMinutes, 450, night: true)
        func result(_ age: Double) -> VitalitySnapshot { Fixture.assess([sleep, Fixture.sample(.heartRate, 150, age: age)]) }
        XCTAssertEqual(result(0).score, 54)
        XCTAssertEqual(result(3600).score, 66)
        XCTAssertEqual(result(3600).score, result(3601).score)
        XCTAssertEqual(result(21599).score, result(21600).score)
        XCTAssertEqual(result(21600).subscores, [.sleep: 100])
        XCTAssertNil(Fixture.assess([Fixture.sample(.heartRate, 150, age: 21600)]).score)
    }
    func testOlderDaytimeEvidenceCarriesLessWeightWithinDimension() {
        let old = Fixture.sample(.hrvSDNN, 15, age: 3600)
        let pulse = Fixture.sample(.heartRate, 75)
        XCTAssertEqual(Fixture.assess([pulse, old]).score, 85)
    }
    func testMultipleNightAnomaliesCompound() {
        let samples = [Fixture.sample(.respiratoryRate, 18, night: true),
                       Fixture.sample(.oxygenPercent, 95.5, night: true)]
        XCTAssertEqual(Fixture.assess(samples).score, 75)
    }
    func testLatestValidSampleWinsAndOrderingIsStable() {
        let samples = [Fixture.sample(.heartRate, 80, age: 100), Fixture.sample(.heartRate, 105),
                       Fixture.sample(.heartRate, .nan), Fixture.sample(.heartRate, 60, age: -10)]
        let result = Fixture.assess(samples)
        XCTAssertEqual(result.score, 60)
        XCTAssertEqual(Fixture.assess(samples.reversed()).score, result.score)
    }
    func testNightAndDayPulseCanBothContribute() {
        let samples = [Fixture.sample(.heartRate, 75, age: 3600, night: true), Fixture.sample(.heartRate, 90)]
        XCTAssertEqual(Fixture.assess(samples).subscores, [.nightVitals: 100, .daytime: 80])
    }
    func testTemperatureCannotScoreWithoutHistory() {
        let temp = Fixture.sample(.wristTemperature, 34.5, night: true)
        XCTAssertNil(Fixture.assess([temp]).score)
        XCTAssertEqual(Fixture.assess([temp], history: Fixture.history(5, metric: .wristTemperature, value: 34.5)).score, 100)
    }
    func testBreathingCheckAtTwoHours() {
        XCTAssertTrue(Fixture.assess().suggestsBreathingCheck)
        XCTAssertFalse(Fixture.assess([Fixture.sample(.hrvSDNN, 45, age: 7200)]).suggestsBreathingCheck)
        XCTAssertTrue(Fixture.assess([Fixture.sample(.hrvSDNN, 45, age: 7201)]).suggestsBreathingCheck)
    }
    func testQuickCheckCompetesWithPulseByTimestamp() throws {
        let check = try XCTUnwrap(QuickCheckSummary(at: Fixture.now, meanBPM: 90, peakBPM: 96,
                                                    standardDeviationBPM: 3, changeBPM: -2))
        XCTAssertEqual(Fixture.assess([Fixture.sample(.heartRate, 75, age: 30)], check: check).score, 80)
        XCTAssertNil(QuickCheckSummary(at: Fixture.now, meanBPM: 90, peakBPM: 85, standardDeviationBPM: 3, changeBPM: 0))
        XCTAssertNil(SleepStages(coreMinutes: 200, deepMinutes: -1, remMinutes: 40))
    }
    func testLevelBoundariesAndClampedScore() {
        for (score, level): (Int, VitalityLevel) in [(0,.rest),(39,.rest),(40,.moderate),(64,.moderate),
                                                     (65,.good),(84,.good),(85,.peak),(100,.peak)] {
            XCTAssertEqual(VitalityLevel(score: score), level)
        }
        XCTAssertEqual(Fixture.assess([Fixture.sample(.heartRate, 300)]).score, 0)
    }
}
