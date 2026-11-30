import XCTest
@testable import AreyouokCore

final class BaselineTests: XCTestCase {
    func testNightPulseAndHRVUseNightHistoryEvenWithDenserDaytimeSampling() {
        for metric in [Metric.heartRate, .hrvSDNN] {
            let day = Fixture.history(14, metric: metric, value: 85)
            let night = (1...14).map { Fixture.sample(metric, 55, age: Double($0) * 86400, night: true) }
            let baseline = Fixture.baseline(day + day + night)
            XCTAssertEqual(baseline.entry(for: metric).center!, 85, accuracy: 1e-10)
            XCTAssertEqual(baseline.entry(for: metric, period: .night).center!, 55, accuracy: 1e-10)
            XCTAssertEqual(baseline.deviation(for: metric, value: 55, period: .night)!, 0, accuracy: 1e-10)
        }
    }
    func testDailyMedianResistsUnevenSamplingAndOutlierDay() throws {
        var history = Fixture.history(6, value: 60)
        history += Array(repeating: Fixture.sample(.heartRate, 200, age: 86400), count: 100)
        let base = Fixture.baseline(history)
        let entry = base.entry(for: .heartRate)
        XCTAssertEqual(entry.days, 6)
        XCTAssertEqual(entry.personalCenter, 60)
        XCTAssertEqual(try XCTUnwrap(entry.center), 75 + (60 - 75) * 6.0 / 14, accuracy: 1e-9)
    }
    func testMedianAndScaledMADForEvenHistory() throws {
        let history = [50, 60, 70, 80, 90, 100].enumerated().map {
            Fixture.sample(.heartRate, Double($0.element), age: Double($0.offset + 1) * 86400)
        }
        let entry = Fixture.baseline(history).entry(for: .heartRate)
        XCTAssertEqual(entry.center, 75)
        XCTAssertEqual(entry.scale, 15 + (15 * 1.4826 - 15) * 6 / 14, accuracy: 1e-8)
    }
    func testColdStartBlendsByDistinctDays() throws {
        for count in 0...14 {
            let history = count == 0 ? [] : Fixture.history(count, value: 60)
            let entry = Fixture.baseline(history).entry(for: .heartRate)
            let share = Double(count) / 14
            XCTAssertEqual(try XCTUnwrap(entry.center), 75 - 15 * share, accuracy: 1e-9)
            XCTAssertEqual(entry.scale, 15 - 7.5 * share, accuracy: 1e-9)
            XCTAssertEqual(entry.isBuilding, count < 14)
            XCTAssertEqual(entry.progressNote, count < 14 ? "个人基线建立中（已收集 \(count)/14 天）" : nil)
        }
    }
    func testWindowExcludesTodayFutureAndOldSamples() {
        let history = Fixture.history(31) + [Fixture.sample(.heartRate, 200), Fixture.sample(.heartRate, 1, age: -86400)]
        XCTAssertEqual(Fixture.baseline(history, days: 0).entry(for: .heartRate).days, 14)
        XCTAssertEqual(Fixture.baseline(history, days: 50).entry(for: .heartRate).days, 30)
    }
    func testTemperatureUsesOnlyPersonalCenter() {
        XCTAssertNil(Fixture.baseline().deviation(for: .wristTemperature, value: 35))
        let base = Fixture.baseline(Fixture.history(1, metric: .wristTemperature, value: 34.5))
        XCTAssertEqual(base.deviation(for: .wristTemperature, value: 34.5), 0)
    }
    func testInvalidValuesRemainMissing() {
        let bad = [Fixture.sample(.hrvSDNN, .nan, age: 86400), Fixture.sample(.oxygenPercent, 103, age: 86400)]
        let base = Fixture.baseline(bad)
        XCTAssertEqual(base.entry(for: .oxygenPercent).days, 0)
        XCTAssertNil(base.deviation(for: .hrvSDNN, value: .infinity))
    }
    func testLocalCalendarAcrossDaylightSavingChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: .init(year: 2025, month: 3, day: 10, hour: 12)))
        let history = try (1...14).map { day in
            MetricSample(.heartRate, 60, at: try XCTUnwrap(calendar.date(byAdding: .day, value: -day, to: calendar.startOfDay(for: now))))
        }
        XCTAssertEqual(PersonalBaselineEngine().build(history: history, at: now, calendar: calendar).entry(for: .heartRate).days, 14)
    }
}
