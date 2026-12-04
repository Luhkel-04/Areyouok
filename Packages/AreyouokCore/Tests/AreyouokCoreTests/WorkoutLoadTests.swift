import XCTest
@testable import AreyouokCore

final class WorkoutLoadTests: XCTestCase {
    private let now = Fixture.now
    private let calendar = Fixture.calendar

    func testHeartRateCurveUsesAgeAndPersonalRestingHeartRate() throws {
        let light = try workout(.cardio, minutes: 60, heartRate: 105)
        let hard = try workout(.cardio, minutes: 60, heartRate: 173)
        let easyLoad = WorkoutLoadEngine.sessionLoad(light, restingHR: 65, maxHR: 185)
        let hardLoad = WorkoutLoadEngine.sessionLoad(hard, restingHR: 65, maxHR: 185)
        XCTAssertLessThan(easyLoad, 5)
        XCTAssertGreaterThan(hardLoad, 90)

        let older = try XCTUnwrap(assess([hard], workoutAge: 65).workoutLoad)
        XCTAssertGreaterThan(older.todayLoad, hardLoad)
        let lowRestingHR = Fixture.baseline(Fixture.history(14, metric: .restingHeartRate, value: 50))
        let personal = try XCTUnwrap(assess([hard], baseline: lowRestingHR).workoutLoad)
        XCTAssertGreaterThan(personal.todayLoad, hardLoad)
    }

    func testStrengthEffortFloorsEnergyFallbackAndRecoveryExemption() throws {
        let strength = try workout(.strength, minutes: 60, heartRate: 105)
        let hardStrength = try workout(.strength, minutes: 60, heartRate: 105, effort: 9)
        let interval = try workout(.hiit, minutes: 60, heartRate: 105)
        let shortStrength = try workout(.strength, minutes: 60, heartRate: 105, effort: 9, activeDuration: 1800)
        let hiking = try workout(.mixed, minutes: 60)
        let intenseHiking = try workout(.mixed, minutes: 60, energy: 650)
        let walk = try workout(.recovery, minutes: 90, heartRate: 110, effort: 9)
        func load(_ record: WorkoutRecord) -> Double {
            WorkoutLoadEngine.sessionLoad(record, restingHR: 65, maxHR: 185)
        }

        XCTAssertEqual(load(strength), 60 * 0.62, accuracy: 1e-9)
        XCTAssertEqual(load(interval), 60 * 0.90, accuracy: 1e-9)
        XCTAssertGreaterThan(load(hardStrength), 100)
        XCTAssertEqual(load(shortStrength), 0.5 * load(hardStrength), accuracy: 1e-9)
        XCTAssertGreaterThan(load(intenseHiking), load(hiking))
        XCTAssertLessThanOrEqual(load(walk), 90 * 0.35 * 0.2 + 1e-9)
        let walkingDay = assess(Array(repeating: walk, count: 12), samples: morning)
        let walkingLoad = try XCTUnwrap(walkingDay.workoutLoad)
        XCTAssertEqual(walkingLoad.daytimePenalty, 0)
        XCTAssertEqual(walkingDay.subscores, assess([], samples: morning).subscores)
        XCTAssertEqual(walkingDay.effectiveWeights, assess([], samples: morning).effectiveWeights)
    }

    func testInvalidOptionalMeasurementsFallBackAndInvalidDurationsAreRejected() throws {
        let invalidStats = try workout(.mixed, minutes: 60, heartRate: .infinity, effort: .nan, energy: -1)
        XCTAssertNil(invalidStats.averageHeartRate)
        XCTAssertNil(invalidStats.effortScore)
        XCTAssertNil(invalidStats.activeEnergyKcal)
        XCTAssertEqual(WorkoutLoadEngine.sessionLoad(invalidStats, restingHR: 65, maxHR: 185), 60 * 0.58)
        XCTAssertNil(WorkoutRecord(interval: DateInterval(start: now, duration: 0), category: .mixed))
        XCTAssertNil(WorkoutRecord(interval: DateInterval(start: now, duration: 86401), category: .mixed))
        XCTAssertNil(WorkoutRecord(interval: invalidStats.interval, category: .mixed, activeDuration: .infinity))
    }

    func testDecayByCategoryAndExcludesFutureAndExpiredWorkouts() throws {
        let categories: [(WorkoutCategory, Double)] = [
            (.recovery, 2), (.cardio, 4), (.mixed, 5), (.hiit, 6), (.strength, 7)
        ]
        for (category, halfLife) in categories {
            let record = try workout(category, minutes: 60, heartRate: 172, effort: 9)
            let start = try XCTUnwrap(assess([record]).workoutLoad)
            let later = try XCTUnwrap(assess([record], at: now.addingTimeInterval(halfLife * 3600)).workoutLoad)
            XCTAssertEqual(later.residualLoad, start.residualLoad / 2, accuracy: 1e-9, category.rawValue)
            XCTAssertNil(assess([record], at: now.addingTimeInterval(86400)).workoutLoad)
            XCTAssertNil(assess([record], at: now.addingTimeInterval(-1)).workoutLoad)
        }
    }

    func testCrossMidnightRetainsResidualWhileTodayAndBaselineRollForward() throws {
        let midnight = try XCTUnwrap(calendar.dateInterval(of: .day, for: now)?.end)
        let record = try workout(.strength, end: midnight.addingTimeInterval(-2 * 3600),
                                 minutes: 75, heartRate: 110, effort: 9)
        let before = try XCTUnwrap(assess([record], at: midnight.addingTimeInterval(-1)).workoutLoad)
        let after = try XCTUnwrap(assess([record], at: midnight.addingTimeInterval(1)).workoutLoad)
        XCTAssertEqual(before.todayWorkoutCount, 1)
        XCTAssertEqual(after.todayWorkoutCount, 0)
        XCTAssertEqual(after.todayLoad, 0)
        XCTAssertEqual(after.residualLoad, before.residualLoad * exp2(-2 / (7 * 3600.0)), accuracy: 1e-9)
        XCTAssertEqual(after.baselineLoad, before.baselineLoad, accuracy: 0.001)
        XCTAssertEqual(after.daytimePenalty, before.daytimePenalty, accuracy: 0.01)
    }

    func testSparseTrainingBuildsBaselineAndTodayDoesNotLeakIntoIt() throws {
        let heavy = try workout(.strength, minutes: 75, heartRate: 110, effort: 9)
        let cold = try XCTUnwrap(assess([heavy]).workoutLoad)
        XCTAssertEqual(cold.baselineLoad, 45)
        XCTAssertTrue(cold.isBuildingBaseline)
        let history = try [2, 6, 10, 14, 18, 24, 27, 29].map { day in
            try workout(.strength, end: now.addingTimeInterval(-Double(day) * 86400),
                        minutes: day == 29 ? 480 : 60, heartRate: 110, effort: 9)
        }
        let trained = try XCTUnwrap(assess([heavy] + history).workoutLoad)
        XCTAssertFalse(trained.isBuildingBaseline)
        XCTAssertEqual(trained.baselineLoad, 60 * 2.2 * 0.9 * 0.9, accuracy: 1e-9)
        XCTAssertLessThan(trained.daytimePenalty, cold.daytimePenalty)
        let light = try workout(.cardio, minutes: 25, heartRate: 119)
        let belowThreshold = try XCTUnwrap(assess([light] + history).workoutLoad)
        XCTAssertEqual(belowThreshold.baselineLoad, trained.baselineLoad, accuracy: 1e-9)
        XCTAssertEqual(belowThreshold.daytimePenalty, 0)
    }

    func testHighHeartRateAndWorkoutLossUseSoftOverlap() throws {
        let exercise = try workout(.hiit, end: now.addingTimeInterval(-10 * 60), minutes: 75, effort: 10)
        let elevated = [0.0, 300, 600].map { Fixture.sample(.heartRate, 130, age: $0) }
        let sensorOnly = try XCTUnwrap(assess([], samples: elevated).subscores[.daytime])
        let workoutOnly = try XCTUnwrap(assess([exercise]).workoutLoad)
        let both = assess([exercise], samples: elevated)
        let raw = workoutOnly.daytimePenalty
        let sensorLoss = 75 - sensorOnly
        let expected = 75 - max(sensorLoss, raw) - 0.25 * min(sensorLoss, raw)
        XCTAssertGreaterThan(sensorLoss, 40)
        XCTAssertEqual(raw, 32, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(both.subscores[.daytime]), expected, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(both.workoutLoad?.daytimePenalty), sensorOnly - expected, accuracy: 1e-9)
        try assertWeightedScore(both)
    }

    func testResidualAfterTwoHoursLowersDayAndTotalWithNormalOrMissingSensors() throws {
        let exercise = try workout(.strength, end: now.addingTimeInterval(-2 * 3600),
                                   minutes: 75, heartRate: 112, effort: 9)
        let normal = [Fixture.sample(.heartRate, 75), Fixture.sample(.hrvRMSSD, 40)]
        let recovered = assess([], samples: morning + normal)
        let stillRecovering = assess([exercise], samples: morning + normal)
        XCTAssertEqual(recovered.score, 75)
        XCTAssertEqual(recovered.subscores[.daytime], 75)
        XCTAssertGreaterThan(try XCTUnwrap(stillRecovering.workoutLoad?.daytimePenalty), 20)
        XCTAssertLessThan(try XCTUnwrap(stillRecovering.score), 68)
        XCTAssertGreaterThan(try XCTUnwrap(stillRecovering.effectiveWeights[.daytime]), 0.20)
        XCTAssertLessThanOrEqual(try XCTUnwrap(stillRecovering.effectiveWeights[.daytime]), 0.35)
        XCTAssertEqual(recovered.subscores[.sleep], stillRecovering.subscores[.sleep])
        XCTAssertEqual(recovered.subscores[.nightVitals], stillRecovering.subscores[.nightVitals])
        try assertWeightedScore(stillRecovering)

        let workoutOnly = assess([exercise])
        XCTAssertTrue(workoutOnly.isLowConfidence)
        XCTAssertTrue(workoutOnly.hasIntradayEvidence)
        XCTAssertEqual(workoutOnly.effectiveWeights[.daytime], 1)
        let stale = Fixture.sample(.heartRate, 130, age: 5 * 3600)
        XCTAssertEqual(assess([exercise], samples: [stale]).score, workoutOnly.score)
        let noSensor = assess([exercise], samples: morning)
        XCTAssertLessThan(try XCTUnwrap(noSensor.score), 75)
        XCTAssertLessThan(try XCTUnwrap(noSensor.effectiveWeights[.daytime]),
                          try XCTUnwrap(stillRecovering.effectiveWeights[.daytime]))
        XCTAssertEqual(WidgetVitalitySnapshot(workoutOnly, calendar: calendar).display(at: now), .current)
        try assertWeightedScore(noSensor)
    }

    func testPositiveSignalsNapAndNightGateRespectTheSameBounds() throws {
        let exercise = try workout(.strength, minutes: 75, heartRate: 112, effort: 9)
        let mild = try workout(.strength, minutes: 38, heartRate: 112, effort: 9)
        let positives = [0.0, 300, 600].flatMap {
            [Fixture.sample(.heartRate, 55, age: $0), Fixture.sample(.hrvRMSSD, 70, age: $0)]
        }
        let ungated = assess([], samples: morning + positives)
        let loaded = assess([exercise], samples: morning + positives)
        XCTAssertGreaterThan(try XCTUnwrap(ungated.subscores[.daytime]), 95)
        XCTAssertLessThan(try XCTUnwrap(loaded.subscores[.daytime]), 75)

        let nap = try XCTUnwrap(NapSummary(interval: DateInterval(start: now.addingTimeInterval(-2400), end: now),
                                         asleepMinutes: 40))
        let withNap = assess([exercise], samples: morning + positives, nap: nap)
        XCTAssertEqual(withNap.napPoints, 8, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(withNap.subscores[.daytime]),
                       try XCTUnwrap(loaded.subscores[.daytime]) + 8, accuracy: 1e-9)
        try assertWeightedScore(withNap)

        let night = morning + [MetricSample(.respiratoryRate, 23, at: wake, period: .night, referenceDate: wake),
                               MetricSample(.oxygenPercent, 89, at: wake, period: .night, referenceDate: wake)]
        let gatedMorning = assess([], samples: night)
        let gatedWithRecovery = assess([mild], samples: night + positives, nap: nap)
        let gatedWithLoad = assess([exercise], samples: night + positives)
        XCTAssertTrue(gatedWithLoad.nightGate.isActive)
        XCTAssertEqual(gatedWithRecovery.effectiveWeights[.daytime], 0.20)
        XCTAssertEqual(gatedWithRecovery.score, gatedMorning.score)
        XCTAssertLessThan(try XCTUnwrap(gatedWithLoad.score), try XCTUnwrap(gatedMorning.score))
        XCTAssertGreaterThan(try XCTUnwrap(gatedWithLoad.workoutLoad?.daytimePenalty), 0)
        try assertWeightedScore(gatedWithLoad)
    }

    func testAdvisorWorkoutAllowlistLocalRecoveryAndSafety() throws {
        let exercise = try workout(.strength, end: now.addingTimeInterval(-2 * 3600),
                                   minutes: 75, heartRate: 112, effort: 9, energy: 545)
        let snapshot = assess([exercise], samples: morning, feeling: .normal)
        let summary = AdvisorSummary(snapshot)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        let fields = try XCTUnwrap(json["workoutLoad"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["level", "relativeRatio", "minutesSinceLatestWorkout",
                                         "latestCategory", "todayWorkoutCount", "isBuildingBaseline"])
        XCTAssertEqual(fields["minutesSinceLatestWorkout"] as? Int, 120)
        XCTAssertEqual(fields["latestCategory"] as? String, "strength")
        XCTAssertNil(AdvisorSummary(assess([])).workoutLoad)
        XCTAssertTrue(try AdvisorPrompt.build(summary).contains("也应结合恢复期建议休息或放缓活动"))
        XCTAssertEqual(LocalAdvisor.advice(for: snapshot).cautionLevel, .paceDown)
        XCTAssertTrue(LocalAdvisor.advice(for: assess([exercise])).summary.contains("残余负荷"))
        let unwell = assess([exercise], samples: morning, feeling: .unwell)
        XCTAssertEqual(LocalAdvisor.advice(for: unwell), SafetyGuardrail.alert(for: .unwell))
        XCTAssertEqual(AdvisorService.resolve("{}", for: unwell), SafetyGuardrail.alert(for: .unwell))
    }

    func testPairedWorkoutSummaryRoundTripsAndLegacyAssessmentDecodes() throws {
        let exercise = try workout(.strength, minutes: 75, effort: 9)
        let snapshot = assess([exercise])
        let assessment = SyncedAssessment(snapshot)
        let state = PhoneState(profile: .default, check: nil, advice: nil, assessment: assessment)
        let bytes = try SyncPayload(.phone(state), stamp: .init(timestamp: now)).wireData()
        XCTAssertLessThan(bytes.count, SyncPayload.maxWireBytes)
        guard case .phone(let restored) = try SyncPayload.decodeWire(bytes, at: now).body else {
            return XCTFail("Expected phone state")
        }
        let received = try XCTUnwrap(restored.assessment)
        XCTAssertEqual(received.snapshot.workoutLoad, snapshot.workoutLoad)
        XCTAssertEqual(received.snapshot.subscores, snapshot.subscores)
        XCTAssertEqual(received.snapshot.effectiveWeights, snapshot.effectiveWeights)
        XCTAssertEqual(WidgetVitalitySnapshot(received, calendar: calendar),
                       WidgetVitalitySnapshot(snapshot, calendar: calendar))
        let old = try JSONDecoder().decode(SyncedAssessment.self, from: Data("""
        {"assessedAt":\(now.timeIntervalSinceReferenceDate),"score":75,
         "subscores":["daytime",75],"effectiveWeights":["daytime",1],
         "nightGateActiveMetrics":[],"isLowConfidence":true,"feeling":"unreported","context":"other"}
        """.utf8))
        XCTAssertNil(old.snapshot.workoutLoad)
        XCTAssertEqual(old.snapshot.score, 75)
        XCTAssertEqual(old.snapshot.subscores, [.daytime: 75])
    }

    func testWorkoutSummaryKeepsExistingWireTrimmingPriority() throws {
        let exercise = try workout(.strength, minutes: 75, effort: 9)
        let assessment = SyncedAssessment(assess([exercise]))
        let checks = (0..<160).reversed().map { offset in
            SyncedCheckRecord(id: UUID(), date: now.addingTimeInterval(-Double(offset)), context: .fitness,
                              feeling: .normal, score: 70, tags: ["力量训练", "高强度运动"])
        }
        let daily = try XCTUnwrap(SyncedDailyScore(date: now, score: 70))
        let state = PhoneState(profile: .default, check: nil, advice: nil,
                               history: .init(daily: [daily], checks: Array(checks)),
                               assessment: assessment, baseline: Fixture.baseline())
        let packet = SyncPayload(.phone(state), stamp: .init(timestamp: now))
        XCTAssertGreaterThan(try JSONEncoder().encode(packet).count, SyncPayload.maxWireBytes)
        let bytes = try packet.wireData()
        XCTAssertLessThanOrEqual(bytes.count, SyncPayload.maxWireBytes)
        guard case .phone(let trimmed) = try SyncPayload.decodeWire(bytes, at: now).body else {
            return XCTFail("Expected a trimmed phone state")
        }
        let kept = try XCTUnwrap(trimmed.history?.checks)
        XCTAssertLessThan(kept.count, checks.count)
        XCTAssertEqual(kept, Array(checks.suffix(kept.count)))
        XCTAssertEqual(trimmed.assessment, assessment)
        XCTAssertEqual(trimmed.baseline, state.baseline)
        XCTAssertEqual(trimmed.history?.daily, [daily])
    }

    private var wake: Date { now.addingTimeInterval(-5 * 3600) }

    private var morning: [MetricSample] {
        [MetricSample(.sleepMinutes, 450, at: wake, period: .night, referenceDate: wake),
         MetricSample(.heartRate, 61, at: wake, period: .night, referenceDate: wake)]
    }

    private func assess(_ workouts: [WorkoutRecord], at date: Date? = nil, samples: [MetricSample] = [],
                        nap: NapSummary? = nil, feeling: Feeling = .unreported, workoutAge: Int? = nil,
                        baseline: PersonalBaseline? = nil) -> VitalitySnapshot {
        let date = date ?? now
        let input = AssessmentInput(samples: samples, feeling: feeling, nap: nap, workouts: workouts, workoutAge: workoutAge)
        return LocalVitalityEngine.assess(input, baseline: baseline ?? Fixture.baseline(), at: date, calendar: calendar)
    }

    private func workout(_ category: WorkoutCategory, end: Date? = nil, minutes: Double,
                         heartRate: Double? = nil, effort: Double? = nil, energy: Double? = nil,
                         activeDuration: TimeInterval? = nil) throws -> WorkoutRecord {
        let end = end ?? now
        let interval = DateInterval(start: end.addingTimeInterval(-minutes * 60), end: end)
        return try XCTUnwrap(WorkoutRecord(interval: interval, category: category, averageHeartRate: heartRate,
                                          activeEnergyKcal: energy, effortScore: effort, activeDuration: activeDuration))
    }

    private func assertWeightedScore(_ snapshot: VitalitySnapshot, file: StaticString = #filePath,
                                     line: UInt = #line) throws {
        let sum = snapshot.subscores.reduce(0) { $0 + $1.value * snapshot.effectiveWeights[$1.key, default: 0] }
        XCTAssertEqual(try XCTUnwrap(snapshot.score, file: file, line: line), Int(sum.rounded()), file: file, line: line)
        XCTAssertEqual(snapshot.effectiveWeights.values.reduce(0, +), 1, accuracy: 1e-9, file: file, line: line)
    }
}
