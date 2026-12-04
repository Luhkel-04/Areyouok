import XCTest
@testable import AreyouokCore

final class MetricSeriesTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.firstWeekday = 2
        return value
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testCalendarBucketsIncludePartialCurrentPeriodAndExcludeOutsideReadings() {
        let now = date(2026, 12, 4, 10, 45)
        let starts: [MetricCurveGranularity: Date] = [.hourly: date(2026, 12, 3, 11), .daily: date(2026, 11, 5),
                                                     .weekly: date(2026, 9, 14), .monthly: date(2026, 1, 1)]
        for grain in MetricCurveGranularity.allCases {
            let series = MetricSeriesAggregator(for: .activeEnergy, granularity: grain, at: now, calendar: calendar)
            XCTAssertEqual(series.bucketStarts.count, grain.bucketCount)
            XCTAssertEqual(series.bucketStarts.first, starts[grain])
            let points = series.bucketStarts.flatMap { bucket in
                [MetricSeriesPoint(date: bucket, value: 2), MetricSeriesPoint(date: bucket.addingTimeInterval(60), value: 4)]
            }
            let outside = [MetricSeriesPoint(date: starts[grain]!.addingTimeInterval(-1), value: 100),
                           MetricSeriesPoint(date: now.addingTimeInterval(1), value: 100)]
            let result = series.aggregate(points + outside)
            XCTAssertEqual(result.map(\.date), series.bucketStarts)
            XCTAssertEqual(result.map(\.value), Array(repeating: 6, count: grain.bucketCount))
        }
    }

    func testHRVUsesLogMedianWithEqualWindowWeightsAndFallsBackPerBucket() {
        let now = date(2026, 12, 4, 11)
        let series = MetricSeriesAggregator(for: .daytimeHRV, granularity: .hourly, at: now, calendar: calendar)
        let first = date(2026, 12, 4, 9)
        let second = date(2026, 12, 4, 10)
        let samples = Array(repeating: MetricSample(.hrvRMSSD, 10, at: first), count: 9)
            + [MetricSample(.hrvRMSSD, 90, at: first.addingTimeInterval(300)), MetricSample(.hrvSDNN, 100, at: first),
               MetricSample(.hrvRMSSD, 0, at: second), MetricSample(.hrvSDNN, 24, at: second),
               MetricSample(.hrvRMSSD, 80, at: second, period: .night), MetricSample(.heartRate, 70, at: second)]
        let result = series.aggregate(series.samplePoints(samples))
        XCTAssertEqual(result.map(\.metric), [.hrvRMSSD, .hrvSDNN])
        XCTAssertEqual(result[0].value, 30, accuracy: 0.00001)
        XCTAssertEqual(result[1].value, 24, accuracy: 0.00001)
    }

    func testCalendarDayUsesWakeDateAndRestingPulseSourceDate() {
        let now = date(2026, 12, 4, 18)
        let evening = date(2026, 12, 3, 23)
        let wake = date(2026, 12, 4, 7)
        let night = MetricSample(.heartRate, 58, at: evening, period: .night, referenceDate: wake)
        let future = MetricSample(.heartRate, 190, at: now.addingTimeInterval(60), period: .night, referenceDate: wake)
        let daily = MetricSeriesAggregator(for: .nightHeartRate, granularity: .daily, at: now, calendar: calendar)
        let hourly = MetricSeriesAggregator(for: .nightHeartRate, granularity: .hourly, at: now, calendar: calendar)
        XCTAssertEqual(daily.samplePoints([night, future]), [.init(date: date(2026, 12, 4), value: 58, metric: .heartRate)])
        XCTAssertEqual(hourly.samplePoints([night]).first?.date, evening)
        let rest = MetricSeriesAggregator(for: .restingHeartRate, granularity: .daily, at: now, calendar: calendar)
        XCTAssertEqual(rest.samplePoints([.init(.restingHeartRate, 60, at: wake, referenceDate: evening)]).first?.date,
                       date(2026, 12, 3))
    }

    func testLongPeriodsUseDailyValuesAndKeepHRVSourcesSeparate() {
        let now = date(2026, 12, 4, 18)
        for grain in [MetricCurveGranularity.weekly, .monthly] {
            let pulse = MetricSeriesAggregator(for: .nightHeartRate, granularity: grain, at: now, calendar: calendar)
            let day1 = date(2026, 12, 1, 4), day2 = date(2026, 12, 2, 4)
            let samples = Array(repeating: MetricSample(.heartRate, 50, at: day1, period: .night), count: 5)
                + [MetricSample(.heartRate, 70, at: day2, period: .night)]
            XCTAssertEqual(pulse.aggregate(pulse.samplePoints(samples)).map(\.value), [60])
            let hrv = MetricSeriesAggregator(for: .nightHRV, granularity: grain, at: now, calendar: calendar)
            let result = hrv.aggregate([.init(date: day1, value: 16, metric: .hrvRMSSD),
                                        .init(date: day2, value: 64, metric: .hrvRMSSD),
                                        .init(date: now, value: 110, metric: .hrvSDNN)])
            XCTAssertEqual(result.first?.value ?? 0, 32, accuracy: 0.00001)
            XCTAssertEqual(result.first?.metric, .hrvRMSSD)
        }
    }

    func testSupportedGranularitiesAndMissingBuckets() {
        let dailyOnly: Set<MetricCurveItem> = [.restingHeartRate, .wristTemperature, .sleepMinutes, .awakeMinutes]
        for item in MetricCurveItem.allCases {
            XCTAssertEqual(item.granularities, dailyOnly.contains(item) ? [.daily, .weekly, .monthly] : MetricCurveGranularity.allCases)
            let curve = MetricSeriesAggregator(for: item, granularity: .hourly, at: date(2026, 12, 4), calendar: calendar)
            XCTAssertEqual(curve.bucketStarts.isEmpty, dailyOnly.contains(item))
            XCTAssertTrue(curve.aggregate(curve.samplePoints([])).isEmpty)
            if dailyOnly.contains(item), let metric = item.metrics.first {
                XCTAssertTrue(curve.samplePoints([.init(metric, 35, at: curve.now, period: .night)]).isEmpty)
            }
        }
        let energy = MetricSeriesAggregator(for: .activeEnergy, granularity: .weekly, at: date(2026, 12, 4), calendar: calendar)
        XCTAssertEqual(energy.aggregate([.init(date: energy.now, value: 0), .init(date: energy.now, value: .nan)]).map(\.value), [0])
    }

    func testDailyBucketsWhenCurrentDayBeginsAtOneAM() {
        var local = calendar
        local.timeZone = TimeZone(identifier: "America/Santiago")!
        let now = date(2026, 9, 6, 16)
        let curve = MetricSeriesAggregator(for: .activeEnergy, granularity: .daily, at: now, calendar: local)
        let yesterday = date(2026, 9, 5, 12)
        XCTAssertEqual(local.component(.hour, from: local.startOfDay(for: now)), 1)
        XCTAssertEqual(curve.bucketStarts.suffix(2), [local.startOfDay(for: yesterday), local.startOfDay(for: now)])
        XCTAssertEqual(curve.aggregate([.init(date: yesterday, value: 5), .init(date: now, value: 3)]).map(\.value), [5, 3])
    }

    func testRepeatedLocalHourGetsTwoSeparateBuckets() {
        var local = calendar
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = date(2026, 11, 1, 12)
        let curve = MetricSeriesAggregator(for: .daytimeHeartRate, granularity: .hourly, at: now, calendar: local)
        let times = [date(2026, 11, 1, 8, 15), date(2026, 11, 1, 9, 15)]
        let result = curve.aggregate(curve.samplePoints(times.map { MetricSample(.heartRate, 65, at: $0) }))
        XCTAssertEqual(result.map { local.component(.hour, from: $0.date) }, [1, 1])
        XCTAssertEqual(Set(result.map(\.date)).count, 2)
    }
}
