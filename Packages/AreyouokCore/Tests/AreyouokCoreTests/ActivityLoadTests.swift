import XCTest
@testable import AreyouokCore

final class ActivityLoadTests: XCTestCase {
    private let now = Fixture.now
    private let calendar = Fixture.calendar

    func testActivityRingsLowerScoreAfterPulseAndHRVRecover() throws {
        let activity = try hardActivity(ending: now.addingTimeInterval(-5400))
        let samples = [Fixture.sample(.sleepMinutes, 450, age: 5 * 3600, night: true),
                       Fixture.sample(.heartRate, 61, age: 6 * 3600, night: true),
                       Fixture.sample(.heartRate, 75), Fixture.sample(.hrvRMSSD, 40)]
        let normal = assess(samples: samples)
        let loaded = assess(activity, samples: samples)
        let load = try XCTUnwrap(loaded.workoutLoad)
        XCTAssertEqual(normal.score, 75)
        XCTAssertEqual(normal.subscores[.daytime], 75)
        XCTAssertEqual(load.todayWorkoutCount, 0)
        XCTAssertEqual(load.hasImplicitActivityToday, true)
        XCTAssertEqual(load.latestActivitySource, .activityRings)
        XCTAssertEqual(loaded.workoutEvidenceAt, now.addingTimeInterval(-5400))
        XCTAssertGreaterThan(load.daytimePenalty, 10)
        XCTAssertLessThan(try XCTUnwrap(loaded.score), 75)
        XCTAssertEqual(loaded.subscores[.sleep], normal.subscores[.sleep])
        XCTAssertEqual(loaded.subscores[.nightVitals], normal.subscores[.nightVitals])
        let sum = loaded.subscores.reduce(0) { $0 + $1.value * loaded.effectiveWeights[$1.key, default: 0] }
        XCTAssertEqual(loaded.score, Int(sum.rounded()))
    }

    func testUnconcentratedWalkingDoesNotBecomeDaytimeEvidence() throws {
        let walking = try (0..<16).map { offset in
            try bucket(end: now.addingTimeInterval(-Double(offset) * 1800), energy: 300 / 16, heartRate: 104)
        }
        let normal = assess(samples: [Fixture.sample(.heartRate, 75)])
        let walkDay = assess(walking, samples: [Fixture.sample(.heartRate, 75)])
        XCTAssertNil(walkDay.workoutLoad)
        XCTAssertEqual(walkDay.subscores, normal.subscores)
        XCTAssertEqual(walkDay.effectiveWeights, normal.effectiveWeights)
        XCTAssertNil(assess(walking).score)
    }

    func testQualificationUsesRemainingExerciseTimeEnergyOrHeartRateCorroboration() throws {
        let exercise = try bucket(energy: 0, exercise: 3)
        XCTAssertGreaterThan(try XCTUnwrap(assess([exercise]).workoutLoad).todayLoad, 0)
        let half = try workout(start: exercise.interval.start, end: now.addingTimeInterval(-900))
        XCTAssertEqual(assess([exercise], workouts: [half]).workoutLoad, assess(workouts: [half]).workoutLoad)
        let energyOnly = try bucket(energy: 2.9 * 30 * (1540.0 / 1440))
        XCTAssertNotNil(assess([energyOnly]).workoutLoad)
        let lowEnergy = try bucket(energy: 1.9 * 30 * (1540.0 / 1440), heartRate: 118)
        let corroborated = try bucket(energy: lowEnergy.activeEnergyKcal, heartRate: 120)
        XCTAssertNil(assess([lowEnergy]).workoutLoad)
        XCTAssertNotNil(assess([corroborated]).workoutLoad)
        XCTAssertEqual(assess([corroborated], workouts: [half]).workoutLoad, assess(workouts: [half]).workoutLoad)
    }

    func testWorkoutCoverageUsesUnionForFullAndPartialOverlap() throws {
        let activity = try bucket(energy: 195, exercise: 18)
        let full = try workout(start: activity.interval.start, end: now)
        let explicitOnly = assess(workouts: [full])
        XCTAssertEqual(assess([activity], workouts: [full]).workoutLoad, explicitOnly.workoutLoad)

        let leading = try workout(start: activity.interval.start, end: now.addingTimeInterval(-600))
        let nested = try workout(start: now.addingTimeInterval(-1200), end: now.addingTimeInterval(-900))
        let workouts = [nested, leading]
        let ringsOnly = try XCTUnwrap(assess([activity]).workoutLoad)
        let explicitLoad = try XCTUnwrap(assess(workouts: workouts).workoutLoad)
        let fused = try XCTUnwrap(assess([activity], workouts: workouts).workoutLoad)
        XCTAssertEqual(fused.todayLoad, explicitLoad.todayLoad + ringsOnly.todayLoad / 3, accuracy: 1e-9)
        XCTAssertEqual(fused.residualLoad, explicitLoad.residualLoad + ringsOnly.residualLoad / 3, accuracy: 1e-9)
        XCTAssertEqual(fused.todayWorkoutCount, 2)
        XCTAssertEqual(fused.latestActivitySource, .activityRings)

        let trailing = try workout(start: now.addingTimeInterval(-660), end: now)
        XCTAssertEqual(assess([activity], workouts: [trailing, leading]).workoutLoad,
                       assess(workouts: [trailing, leading]).workoutLoad)
    }

    func testBasalNormalizationForBothSourcesAndEqualRelativeIntensity() throws {
        let activity = try hardActivity(ending: now, energy: 400)
        let low = try XCTUnwrap(assess(activity, basal: 1300).workoutLoad)
        let high = try XCTUnwrap(assess(activity, basal: 1900).workoutLoad)
        XCTAssertGreaterThan(low.todayLoad, high.todayLoad * 1.3)
        let scaled = try hardActivity(ending: now, energy: 400 * 1900 / 1300)
        XCTAssertEqual(try XCTUnwrap(assess(scaled, basal: 1900).workoutLoad).todayLoad, low.todayLoad, accuracy: 1e-9)
        let explicit = try workout(start: now.addingTimeInterval(-3600), end: now, energy: 400)
        let lowExplicit = try XCTUnwrap(assess(workouts: [explicit], basal: 1300).workoutLoad)
        let highExplicit = try XCTUnwrap(assess(workouts: [explicit], basal: 1900).workoutLoad)
        XCTAssertGreaterThan(lowExplicit.todayLoad, highExplicit.todayLoad * 1.2)
    }

    func testInvalidBasalUsesSexAndAgeBandReference() throws {
        let adult = UserProfile(age: 40, sex: .female)
        let older = UserProfile(age: 62, sex: .female)
        let oldest = UserProfile(age: 75, sex: .female)
        XCTAssertEqual(WorkoutLoadEngine.effectiveDailyBasalKcal(measured: nil, profile: adult), 1380)
        XCTAssertEqual(WorkoutLoadEngine.effectiveDailyBasalKcal(measured: .nan, profile: older), 1380 * 0.94)
        XCTAssertEqual(WorkoutLoadEngine.effectiveDailyBasalKcal(measured: 800, profile: oldest), 1380 * 0.86)
        XCTAssertEqual(WorkoutLoadEngine.effectiveDailyBasalKcal(measured: nil, profile: .init(sex: .male)), 1700)
        XCTAssertEqual(WorkoutLoadEngine.effectiveDailyBasalKcal(measured: nil, profile: .default), 1540)
        let activity = try hardActivity(ending: now)
        XCTAssertEqual(assess(activity, basal: 1380, profile: adult).workoutLoad,
                       assess(activity, basal: .infinity, profile: adult).workoutLoad)
    }

    func testOlderAdultsCarryMoreResidualLoadInBothTracks() throws {
        let end = now.addingTimeInterval(-4.5 * 3600)
        let activity = try bucket(end: end, energy: 250, exercise: 20)
        let adult = UserProfile(age: 45)
        for age in [62, 67, 75] {
            let older = UserProfile(age: age)
            let youngerRings = try XCTUnwrap(assess([activity], profile: adult).workoutLoad)
            let olderRings = try XCTUnwrap(assess([activity], profile: older).workoutLoad)
            XCTAssertEqual(youngerRings.residualLoad, youngerRings.todayLoad / 2, accuracy: 1e-9)
            XCTAssertEqual(olderRings.residualLoad, olderRings.todayLoad * exp2(-1 / 1.2), accuracy: 1e-9)
            let session = try workout(start: end.addingTimeInterval(-3600), end: end)
            let youngerWorkout = try XCTUnwrap(assess(workouts: [session], profile: adult).workoutLoad)
            let olderWorkout = try XCTUnwrap(assess(workouts: [session], profile: older).workoutLoad)
            XCTAssertEqual(olderWorkout.todayLoad, youngerWorkout.todayLoad)
            XCTAssertGreaterThan(olderWorkout.residualLoad, youngerWorkout.residualLoad)
        }
    }

    func testActivityOnlyHistoryBuildsBaselineAndReducesUsualExercisePenalty() throws {
        let end = now.addingTimeInterval(-5400)
        let current = try hardActivity(ending: end, energy: 600)
        let regular = try (1...28).flatMap { day in
            try hardActivity(ending: end.addingTimeInterval(-Double(day) * 86400), energy: 650)
        }
        let beginner = try XCTUnwrap(assess(current).workoutLoad)
        let established = try XCTUnwrap(assess(current + regular).workoutLoad)
        XCTAssertGreaterThan(beginner.daytimePenalty, 15)
        XCTAssertTrue(beginner.isBuildingBaseline)
        XCTAssertFalse(established.isBuildingBaseline)
        XCTAssertGreaterThan(established.baselineLoad, 2 * beginner.baselineLoad)
        XCTAssertEqual(established.daytimePenalty, 0)
        let twoWeeks = try XCTUnwrap(assess(current + regular.prefix(28)).workoutLoad)
        XCTAssertFalse(twoWeeks.isBuildingBaseline)
        XCTAssertEqual(twoWeeks.baselineLoad, established.baselineLoad, accuracy: 1e-9)

        let historicalWorkouts = try (3...9).map { day in
            let earlierEnd = current[0].interval.start.addingTimeInterval(-Double(day) * 86400)
            return try workout(start: earlierEnd.addingTimeInterval(-1800), end: earlierEnd)
        }
        let combined = try XCTUnwrap(assess(current + regular, workouts: historicalWorkouts).workoutLoad)
        XCTAssertGreaterThan(combined.baselineLoad, established.baselineLoad)
    }

    func testImplicitMidnightBucketBelongsToPreviousDayAndDecaysFor24Hours() throws {
        let midnight = calendar.startOfDay(for: now)
        let activity = try bucket(end: midnight, energy: 230, exercise: 18)
        let future = try bucket(end: now.addingTimeInterval(3600), energy: 230, exercise: 18)
        let atMidnight = try XCTUnwrap(assess([activity], at: midnight).workoutLoad)
        let after = try XCTUnwrap(assess([activity, future], at: midnight.addingTimeInterval(1)).workoutLoad)
        XCTAssertEqual(atMidnight.todayLoad, 0)
        XCTAssertNil(atMidnight.hasImplicitActivityToday)
        XCTAssertEqual(after.residualLoad, atMidnight.residualLoad * exp2(-1 / (4.5 * 3600)), accuracy: 1e-9)
        XCTAssertNil(assess([future]).workoutLoad)
        XCTAssertNil(assess([activity], at: midnight.addingTimeInterval(86400)).workoutLoad)
    }

    func testBucketsRejectInvalidNumbersAndIntervals() {
        let span = DateInterval(start: now, duration: 1800)
        XCTAssertNil(ActivityBucket(interval: span, activeEnergyKcal: .infinity, exerciseMinutes: 2))
        XCTAssertNil(ActivityBucket(interval: span, activeEnergyKcal: 10, exerciseMinutes: .nan))
        XCTAssertNil(ActivityBucket(interval: span, activeEnergyKcal: -1, exerciseMinutes: 2))
        XCTAssertNil(ActivityBucket(interval: span, activeEnergyKcal: 10, exerciseMinutes: 31))
        XCTAssertNil(ActivityBucket(interval: DateInterval(start: now, duration: 3601), activeEnergyKcal: 10, exerciseMinutes: 2))
        XCTAssertNotNil(ActivityBucket(interval: span, activeEnergyKcal: 0, exerciseMinutes: 0))
    }

    func testRingSummaryAllowlistAndSafety() throws {
        let activity = try hardActivity(ending: now.addingTimeInterval(-5400))
        let loaded = assess(activity, feeling: .normal)
        let data = try JSONEncoder().encode(AdvisorSummary(loaded))
        let summary = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try XCTUnwrap(summary["workoutLoad"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["level", "relativeRatio", "minutesSinceLatestWorkout",
                                         "todayWorkoutCount", "isBuildingBaseline", "source"])
        XCTAssertEqual(fields["minutesSinceLatestWorkout"] as? Int, 90)
        XCTAssertEqual(fields["source"] as? String, "activityRings")
        XCTAssertEqual(fields["todayWorkoutCount"] as? Int, 0)
        XCTAssertEqual(LocalAdvisor.advice(for: loaded).cautionLevel, .paceDown)
        XCTAssertEqual(LocalAdvisor.advice(for: assess(activity, feeling: .unwell)),
                       SafetyGuardrail.alert(for: .unwell))
    }

    func testRingSummarySyncRoundTripsAndOlderWorkoutSummaryDecodes() throws {
        let activity = try hardActivity(ending: now)
        let snapshot = assess(activity)
        let synced = SyncedAssessment(snapshot)
        let bytes = try SyncPayload(.phone(.init(profile: .default, check: nil, advice: nil, assessment: synced)),
                                    stamp: .init(timestamp: now)).wireData()
        XCTAssertLessThan(bytes.count, SyncPayload.maxWireBytes)
        guard case .phone(let phone) = try SyncPayload.decodeWire(bytes, at: now).body else {
            return XCTFail("Expected a phone state")
        }
        XCTAssertEqual(phone.assessment?.snapshot.workoutLoad, snapshot.workoutLoad)
        XCTAssertEqual(phone.assessment?.snapshot.score, snapshot.score)
        let legacy = try JSONDecoder().decode(WorkoutLoadSnapshot.self, from: Data("""
        {"todayLoad":45,"residualLoad":45,"baselineLoad":45,"relativeRatio":1,"level":"moderate","daytimePenalty":0,
         "latestWorkoutEndedAt":\(now.timeIntervalSinceReferenceDate),"latestWorkoutCategory":"cardio",
         "todayWorkoutCount":1,"isBuildingBaseline":true}
        """.utf8))
        XCTAssertTrue(legacy.isValid)
        XCTAssertNil(legacy.latestImplicitActivityEndedAt)
        XCTAssertEqual(legacy.latestActivitySource, .explicit)
        XCTAssertEqual(legacy.latestActivityEndedAt, now)
    }

    private func assess(_ activity: [ActivityBucket] = [], workouts: [WorkoutRecord] = [], at: Date? = nil,
                        basal: Double? = 1540, profile: UserProfile = .default,
                        samples: [MetricSample] = [], feeling: Feeling = .unreported) -> VitalitySnapshot {
        let input = AssessmentInput(samples: samples, feeling: feeling, workouts: workouts,
                                    activityBuckets: activity, dailyBasalEnergyKcal: basal)
        return LocalVitalityEngine.assess(input, baseline: Fixture.baseline(), profile: profile,
                                         at: at ?? now, calendar: calendar)
    }

    private func bucket(end: Date? = nil, energy: Double, exercise: Double = 0,
                        heartRate: Double? = nil) throws -> ActivityBucket {
        let end = end ?? now
        return try XCTUnwrap(ActivityBucket(interval: DateInterval(start: end.addingTimeInterval(-1800), end: end),
                                            activeEnergyKcal: energy, exerciseMinutes: exercise, averageHeartRate: heartRate))
    }

    private func hardActivity(ending end: Date, energy: Double = 400) throws -> [ActivityBucket] {
        [try bucket(end: end.addingTimeInterval(-1800), energy: energy / 2, exercise: 17),
         try bucket(end: end, energy: energy / 2, exercise: 18)]
    }

    private func workout(start: Date, end: Date, energy: Double? = nil) throws -> WorkoutRecord {
        try XCTUnwrap(WorkoutRecord(interval: DateInterval(start: start, end: end), category: .cardio,
                                    activeEnergyKcal: energy))
    }
}
