import XCTest
@testable import AreyouokCore

final class ProfileBaselineTests: XCTestCase {
    func testColdStartUsesAgeSexAndPeriod() throws {
        let young = UserProfile(age: 25, sex: .male)
        let older = UserProfile(age: 65, sex: .female)
        let samples = [Fixture.sample(.hrvRMSSD, 30, night: true), Fixture.sample(.heartRate, 66, night: true),
                       Fixture.sample(.sleepMinutes, 420, night: true)]
        let youngBase = baseline(profile: young)
        let olderBase = baseline(profile: older)
        XCTAssertEqual(youngBase.entry(for: .hrvRMSSD, period: .night).center, 46)
        XCTAssertEqual(olderBase.entry(for: .hrvRMSSD, period: .night).center, 25)
        XCTAssertEqual(youngBase.entry(for: .heartRate, period: .night).center, 59)
        XCTAssertEqual(olderBase.entry(for: .heartRate, period: .night).center, 63)
        XCTAssertEqual(olderBase.entry(for: .heartRate).center, 77)
        XCTAssertEqual(youngBase.entry(for: .sleepMinutes).center, 450)
        XCTAssertEqual(olderBase.entry(for: .sleepMinutes).center, 435)
        XCTAssertNil(olderBase.entry(for: .wristTemperature).center)
        XCTAssertNil(youngBase.entry(for: .sleepMinutes).personalCenter)
        XCTAssertLessThan(try XCTUnwrap(score(samples, using: youngBase, profile: young).score),
                          try XCTUnwrap(score(samples, using: olderBase, profile: older).score))
        XCTAssertEqual(baseline(profile: .default).entry(for: .heartRate, period: .night).center, 61)
    }

    func testSleepBonusCapChangesAt65() throws {
        func sleep(_ minutes: Double, age: Int) throws -> Double {
            let profile = UserProfile(age: age)
            let current = Fixture.sample(.sleepMinutes, minutes, night: true)
            return try XCTUnwrap(score([current], using: baseline(profile: profile), profile: profile).subscores[.sleep])
        }
        XCTAssertGreaterThan(try sleep(540, age: 64), try sleep(480, age: 64))
        XCTAssertEqual(try sleep(540, age: 65), try sleep(480, age: 65))
        XCTAssertEqual(PopulationReference.sleepBonusRange(for: UserProfile(ageBand: .age70Plus)), 420...480)
    }

    func testChronicShortSleepRemainsBelowAnchorAndImprovementIsRewarded() throws {
        let profile = UserProfile(age: 25)
        let history = Fixture.history(20, metric: .sleepMinutes, value: 300)
        let base = baseline(history, profile: profile)
        let entry = base.entry(for: .sleepMinutes)
        XCTAssertEqual(entry.days, 20)
        XCTAssertFalse(entry.isBuilding)
        XCTAssertTrue(entry.isDrifted)
        XCTAssertEqual(entry.personalCenter, 300)
        XCTAssertEqual(entry.center, 322.5)
        let short = score([Fixture.sample(.sleepMinutes, 300, night: true)], using: base, profile: profile)
        let recovered = score([Fixture.sample(.sleepMinutes, 450, night: true)], using: base, profile: profile)
        XCTAssertLessThan(try XCTUnwrap(short.score), 75)
        XCTAssertGreaterThan(try XCTUnwrap(recovered.score) - XCTUnwrap(short.score), 5)
        XCTAssertFalse(baseline(Array(history.prefix(4)), profile: profile).entry(for: .sleepMinutes).isDrifted)
        XCTAssertTrue(baseline(Array(history.prefix(5)), profile: profile).entry(for: .sleepMinutes).isDrifted)
    }

    func testStableAthleticValuesAreNeverPulledTowardPopulation() throws {
        let profile = UserProfile(age: 25, sex: .male)
        let history = Fixture.history(20, metric: .restingHeartRate, value: 48) +
            Fixture.history(20, metric: .hrvRMSSD, value: 85)
        let base = baseline(history, profile: profile)
        for (metric, value) in [(Metric.restingHeartRate, 48.0), (.hrvRMSSD, 85)] {
            let entry = base.entry(for: metric, period: .night)
            XCTAssertFalse(entry.isDrifted)
            XCTAssertEqual(try XCTUnwrap(entry.center), value, accuracy: 1e-9)
            XCTAssertEqual(entry.center, entry.personalCenter)
        }
    }

    func testAnchorUsesLogDomainAndOnlyActsInAdverseDirections() throws {
        let profile = UserProfile(age: 25, sex: .male)
        let history = Fixture.history(20, metric: .hrvRMSSD, value: 10) +
            Fixture.history(20, metric: .restingHeartRate, value: 90) +
            Fixture.history(20, metric: .heartRate, value: 90)
        let base = baseline(history, profile: profile)
        let rmssd = base.entry(for: .hrvRMSSD, period: .night)
        XCTAssertEqual(try XCTUnwrap(rmssd.personalCenter), 10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(rmssd.center), 10 * pow(26.0 / 10, 0.25), accuracy: 1e-9)
        XCTAssertTrue(rmssd.isDrifted)
        XCTAssertEqual(base.entry(for: .restingHeartRate).center, 87)
        XCTAssertTrue(base.entry(for: .restingHeartRate).isDrifted)
        XCTAssertEqual(base.entry(for: .heartRate).center, 90)
        XCTAssertFalse(base.entry(for: .heartRate).isDrifted)
    }

    func testScheduleGroupsCrossMidnightAndNightShiftSamples() throws {
        let calendar = Fixture.calendar
        let today = calendar.startOfDay(for: Fixture.now)
        let yesterday = today.addingTimeInterval(-86400)
        let tomorrow = today.addingTimeInterval(86400)
        func nightSample(at day: Date, minute: Int, reference: Date? = nil) -> MetricSample {
            MetricSample(.heartRate, 61, at: day.addingTimeInterval(Double(minute * 60)),
                         period: .night, referenceDate: reference)
        }
        let ordinary = try XCTUnwrap(SleepSchedule(bedtimeMinutes: 23 * 60 + 30, wakeMinutes: 7 * 60))
        XCTAssertEqual(ordinary.nightBoundaryMinutes, 15 * 60 + 15)
        let evening = nightSample(at: yesterday, minute: 16 * 60)
        XCTAssertEqual(evening.referenceDay(in: calendar), yesterday)
        XCTAssertEqual(evening.referenceDay(in: calendar, sleepSchedule: ordinary), today)
        XCTAssertEqual(nightSample(at: yesterday, minute: 15 * 60 + 14).referenceDay(in: calendar, sleepSchedule: ordinary), yesterday)
        let night = try XCTUnwrap(ordinary.estimatedNightWindow(forWakeDay: today, in: calendar))
        XCTAssertEqual(night.start, today.addingTimeInterval(-1800))
        XCTAssertEqual(night.end, today.addingTimeInterval(7 * 3600))
        let profile = UserProfile(sleepSchedule: ordinary)
        let base = baseline([evening], profile: profile)
        XCTAssertEqual(base.entry(for: .heartRate, period: .night).days, 0)
        XCTAssertEqual(score([evening], using: base, profile: profile).evidence.first { $0.metric == .heartRate }?.freshness,
                       .overnight)

        let shift = try XCTUnwrap(SleepSchedule(bedtimeMinutes: 9 * 60, wakeMinutes: 17 * 60))
        XCTAssertEqual(shift.nightBoundaryMinutes, 60)
        XCTAssertEqual(nightSample(at: tomorrow, minute: 59).referenceDay(in: calendar, sleepSchedule: shift), today)
        XCTAssertEqual(nightSample(at: tomorrow, minute: 60).referenceDay(in: calendar, sleepSchedule: shift), tomorrow)
        XCTAssertEqual(nightSample(at: today, minute: 9 * 60).referenceDay(in: calendar, sleepSchedule: shift), today)
        XCTAssertEqual(nightSample(at: today, minute: 0, reference: today).referenceDay(in: calendar, sleepSchedule: shift), today)
        let shiftWindow = try XCTUnwrap(shift.estimatedNightWindow(forWakeDay: today, in: calendar))
        XCTAssertEqual(shiftWindow.start, today.addingTimeInterval(9 * 3600))
        XCTAssertEqual(shiftWindow.end, today.addingTimeInterval(17 * 3600))
    }

    func testScheduleRetainsLocalClockTimesAcrossDaylightSavingChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let wakeDay = try XCTUnwrap(calendar.date(from: .init(year: 2025, month: 3, day: 9)))
        let schedule = try XCTUnwrap(SleepSchedule(bedtimeMinutes: 23 * 60, wakeMinutes: 7 * 60))
        let window = try XCTUnwrap(schedule.estimatedNightWindow(forWakeDay: wakeDay, in: calendar))
        XCTAssertEqual(calendar.component(.hour, from: window.start), 23)
        XCTAssertEqual(calendar.component(.hour, from: window.end), 7)
        XCTAssertEqual(window.duration, 7 * 3600)
        XCTAssertEqual(SleepSchedule.nightReferenceDay(for: window.start, in: calendar, schedule: schedule), wakeDay)
    }

    private func baseline(_ samples: [MetricSample] = [], profile: UserProfile) -> PersonalBaseline {
        PersonalBaselineEngine(windowDays: 30).build(history: samples, profile: profile,
                                                     at: Fixture.now, calendar: Fixture.calendar)
    }

    private func score(_ samples: [MetricSample], using baseline: PersonalBaseline, profile: UserProfile) -> VitalitySnapshot {
        LocalVitalityEngine.assess(.init(samples: samples), baseline: baseline, profile: profile,
                                   at: Fixture.now, calendar: Fixture.calendar)
    }
}
