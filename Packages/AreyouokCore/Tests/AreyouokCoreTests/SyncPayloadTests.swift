import XCTest
@testable import AreyouokCore

final class SyncPayloadTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1743778800)
    func roundTrip(_ packet: SyncPayload) throws -> SyncPayload {
        try JSONDecoder().decode(SyncPayload.self, from: JSONEncoder().encode(packet))
    }

    func testAllEventTypesRoundTripAndPreferencesResolve() throws {
        let stamp = SyncStamp(timestamp: now)
        let check = SyncedSelfCheck(stamp: stamp, context: .outdoors, feeling: .great)
        let profile = UserProfile(age: 65, sex: .female, sleepSchedule: .init(bedtimeMinutes: 1380, wakeMinutes: 400))
        let summary = try XCTUnwrap(QuickCheckSummary(at: now, meanBPM: 70, peakBPM: 75, standardDeviationBPM: 2, changeBPM: -3))
        let state = PhoneState(profile: profile, check: check, advice: nil)
        XCTAssertEqual(profile, state.preferences.profile)
        for body in [SyncPayload.Body.quickCheck(summary), .phone(state), .receipt(stamp.eventID), .requestSync,
                     .selfCheck(context: check.context, feeling: check.feeling)] {
            let packet = SyncPayload(body, stamp: stamp)
            XCTAssertEqual(try roundTrip(packet), packet)
        }
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state.preferences)) as? [String: Any]
        XCTAssertEqual(Set(fields?.keys.map { $0 } ?? []), ["ageBand", "sex", "sleepSchedule", "isOlderAdult"])
        let checkFields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(check)) as? [String: Any]
        XCTAssertEqual(Set(checkFields?.keys.map { $0 } ?? []), ["stamp", "context", "feeling"])
    }

    func testRejectVersionInvalidEnumInvalidNumbersAndFutureSample() throws {
        let packet = SyncPayload(.selfCheck(context: .work, feeling: .normal))
        let text = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
        for invalid in [text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
                        text.replacingOccurrences(of: "\"normal\"", with: "\"invalid\"")] {
            XCTAssertThrowsError(try JSONDecoder().decode(SyncPayload.self, from: Data(invalid.utf8)))
        }
        let q = try XCTUnwrap(QuickCheckSummary(at: now, meanBPM: 70, peakBPM: 80, standardDeviationBPM: 5, changeBPM: 8))
        let json = String(decoding: try JSONEncoder().encode(q), as: UTF8.self)
        for (key, value) in [("peakBPM", 40), ("meanBPM", 351), ("standardDeviationBPM", -1), ("changeBPM", 81)] {
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            object[key] = value
            XCTAssertThrowsError(try JSONDecoder().decode(QuickCheckSummary.self, from: JSONSerialization.data(withJSONObject: object)))
        }
        XCTAssertThrowsError(try roundTrip(SyncPayload(.quickCheck(q), stamp: .init(timestamp: now.addingTimeInterval(-61)))))
    }

    func testHeadlineBoundToCheckLevelAndTime() throws {
        let check = SyncedSelfCheck(stamp: .init(timestamp: now), context: .rest, feeling: .normal)
        let advice = VitalityAdvice(headline: "留意节奏", summary: "说明", actionAdvice: ["休息"],
                                    keyDrivers: [], cautionLevel: .paceDown, dataConfidenceNote: "近期样本")
        let title = try XCTUnwrap(SyncedHeadline(advice: advice, level: .good, check: check, at: now))
        let state = PhoneState(profile: .default, check: check, advice: title)
        XCTAssertEqual(try roundTrip(.init(.phone(state), stamp: .init(timestamp: now))).body, .phone(state))
        let cal = Fixture.calendar
        XCTAssertTrue(title.matches(level: .good, check: check, at: now, calendar: cal))
        XCTAssertTrue(title.matches(level: .good, check: check, at: now.addingTimeInterval(3599), calendar: cal))
        XCTAssertFalse(title.matches(level: .rest, check: check, at: now, calendar: cal))
        XCTAssertFalse(title.matches(level: .good, check: check, at: now.addingTimeInterval(3600), calendar: cal))
        XCTAssertFalse(title.matches(level: .good, check: .init(context: .rest, feeling: .normal), at: now, calendar: cal))
        XCTAssertNil(SyncedHeadline(advice: advice, level: .good, check: .init(context: .rest, feeling: .unwell), at: now))
        XCTAssertNil(SyncedHeadline(advice: advice, level: .good, check: .init(context: .rest, feeling: .unreported), at: now))
    }

    func testReadsOriginalV1PhoneState() throws {
        let id = "00000000-0000-0000-0000-000000000001"
        let seconds = now.timeIntervalSinceReferenceDate
        let bytes = Data("""
        {"version":1,"stamp":{"eventID":"\(id)","timestamp":\(seconds)},
         "body":{"phone":{"_0":{
           "preferences":{"ageBand":"unspecified","sex":"unspecified","isOlderAdult":false},
           "check":{"stamp":{"eventID":"\(id)","timestamp":\(seconds)},"context":"rest","feeling":"normal"},
           "advice":{"headline":"\(String(repeating: "🌿", count: 100))","cautionLevel":"paceDown",
                     "generatedAt":\(seconds),"level":"good","feeling":"normal","selfCheckID":"\(id)"}
        }}}}
        """.utf8)
        guard case .phone(let state) = try SyncPayload.decodeWire(bytes, at: now).body else {
            return XCTFail("Expected the original phone state")
        }
        XCTAssertEqual(state.advice?.headline.count, 100)
        XCTAssertNil(state.advice?.summary)
        XCTAssertNil(state.advice?.actionAdvice)
        XCTAssertNil(state.history)
        XCTAssertNil(state.assessment)
        XCTAssertNil(state.baseline)
    }

    func testExtendedPhoneStateRoundTripsOnlyAllowedFields() throws {
        let check = SyncedSelfCheck(stamp: .init(timestamp: now), context: .other, feeling: .tired)
        let advice = VitalityAdvice(headline: "留意节奏", summary: "放慢一点",
                                    actionAdvice: ["休息", "补水", "第三条"], keyDrivers: ["内部说明"],
                                    cautionLevel: .paceDown, dataConfidenceNote: "近期样本", mismatchInsight: "和体感不同")
        let record = SelfCheckRecord(id: check.stamp.eventID, date: now, context: .other, feeling: check.feeling,
                                     score: 72, customContext: "私人活动名称", note: "私人原文",
                                     tags: ["咖啡", "私人标签", "睡眠不足"])
        let title = try XCTUnwrap(SyncedHeadline(advice: advice, level: .good, check: check, at: now))
        let daily = try XCTUnwrap(SyncedDailyScore(date: now, score: 72))
        let review = SyncedTrendReview(.init(headline: "一周概览", patternSummary: "完整复盘",
                                            weeklyAdvice: "留出休息时间", confidenceNote: "样本有限"))
        let history = SyncedHistory(daily: [daily], checks: [.init(record)], review: review)
        let state = PhoneState(profile: .default, check: check, advice: title, history: history)
        let packet = SyncPayload(.phone(state), stamp: .init(timestamp: now))
        let bytes = try packet.wireData()
        XCTAssertEqual(try SyncPayload.decodeWire(bytes, at: now), packet)
        XCTAssertEqual(title.actionAdvice, ["休息", "补水"])
        XCTAssertEqual(title.mismatchInsight, "和体感不同")
        XCTAssertEqual(history.checks.map(\.tags), [["咖啡", "睡眠不足"]])
        let json = String(decoding: bytes, as: UTF8.self)
        for field in ["note", "customContext", "apiKey", "birthDate", "keyDrivers", "patternSummary",
                      "私人活动名称", "私人原文", "私人标签"] {
            XCTAssertFalse(json.contains("\"\(field)\""), field)
        }
    }

    func testWireCapCountsUTF8AndEscapesAndTrimsOldestFirst() throws {
        let check = SyncedSelfCheck(stamp: .init(timestamp: now), context: .rest, feeling: .normal)
        let longText = String(repeating: "🌿\"\\/", count: 700)
        let title = try XCTUnwrap(SyncedHeadline(
            advice: .init(headline: longText, summary: longText, actionAdvice: [longText, longText],
                          keyDrivers: [], cautionLevel: .normal, dataConfidenceNote: longText),
            level: .good, check: check, at: now
        ))
        let review = SyncedTrendReview(.init(headline: longText, patternSummary: "", weeklyAdvice: longText, confidenceNote: ""))
        let records = (0..<160).map { offset in
            SyncedCheckRecord(id: UUID(), date: now.addingTimeInterval(-Double(offset)), context: .rest,
                              feeling: .normal, score: 75, tags: ["咖啡因", "高强度工作", "夜间觉醒"])
        }
        let daily = try XCTUnwrap(SyncedDailyScore(date: now, score: 75))
        let baseline = Fixture.baseline(Fixture.history(14))
        let assessment = SyncedAssessment(Fixture.assess(), checkID: check.stamp.eventID)
        let phoneCheck = SyncedSelfCheck(stamp: check.stamp, context: assessment.context, feeling: assessment.feeling)
        let state = PhoneState(profile: .default, check: phoneCheck, advice: title,
                               history: .init(daily: [daily], checks: Array(records.reversed()), review: review),
                               assessment: assessment, baseline: baseline)
        let packet = SyncPayload(.phone(state), stamp: .init(timestamp: assessment.assessedAt))
        let untrimmed = try JSONEncoder().encode(packet)
        XCTAssertGreaterThan(untrimmed.count, SyncPayload.maxWireBytes)
        XCTAssertThrowsError(try SyncPayload.decodeWire(untrimmed, at: now))
        let bytes = try packet.wireData()
        XCTAssertLessThanOrEqual(bytes.count, SyncPayload.maxWireBytes)
        guard case .phone(let trimmed) = try SyncPayload.decodeWire(bytes, at: assessment.assessedAt).body else {
            return XCTFail("Expected phone state")
        }
        XCTAssertNil(trimmed.history?.review)
        XCTAssertEqual(trimmed.history?.daily, [daily])
        let kept = try XCTUnwrap(trimmed.history?.checks)
        XCTAssertGreaterThan(kept.count, 0)
        XCTAssertEqual(kept.map(\.id), Array(records.prefix(kept.count).reversed()).map(\.id))
        XCTAssertEqual(trimmed.advice, title)
        XCTAssertEqual(trimmed.assessment, assessment)
        XCTAssertEqual(trimmed.baseline, baseline)
        let padded = bytes + Data(repeating: 32, count: SyncPayload.maxWireBytes - bytes.count)
        XCTAssertNoThrow(try SyncPayload.decodeWire(padded, at: assessment.assessedAt))
        XCTAssertThrowsError(try SyncPayload.decodeWire(padded + Data([32]), at: assessment.assessedAt))
    }

    func testAuthorityRoundTripsExactThreeDimensionsAndWidget() throws {
        let fixture = TwoLayerReplayFixture.self
        let source = fixture.assess(.init(night: .gates, afternoon: .load), index: 0,
                                    history: fixture.reference, hoursAfterWake: 10)
        let check = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt), context: source.context, feeling: source.feeling)
        let assessment = SyncedAssessment(source, checkID: check.stamp.eventID)
        let baseline = PersonalBaselineEngine().build(history: fixture.reference, at: source.assessedAt, calendar: fixture.calendar)
        let payload = SyncPayload(.phone(.init(profile: .default, check: check, advice: nil,
                                               assessment: assessment, baseline: baseline)),
                                  stamp: .init(timestamp: source.assessedAt))
        guard case .phone(let state) = try SyncPayload.decodeWire(payload.wireData(), at: source.assessedAt).body else {
            return XCTFail("Expected phone state")
        }
        let restored = try XCTUnwrap(state.assessment)
        XCTAssertEqual(restored, assessment)
        XCTAssertEqual(state.baseline, baseline)
        XCTAssertTrue(baseline.isCurrent(at: source.assessedAt, calendar: fixture.calendar))
        XCTAssertFalse(baseline.isCurrent(at: source.assessedAt.addingTimeInterval(86_400), calendar: fixture.calendar))
        XCTAssertEqual(restored.snapshot.score, source.score)
        XCTAssertEqual(restored.snapshot.subscores, source.subscores)
        XCTAssertEqual(restored.snapshot.effectiveWeights, source.effectiveWeights)
        XCTAssertTrue(restored.snapshot.nightGate.isActive)
        XCTAssertEqual(restored.snapshot.nightGate.activeMetrics, source.nightGate.activeMetrics)
        XCTAssertEqual(restored.snapshot.feeling, source.feeling)
        XCTAssertEqual(restored.snapshot.context, source.context)
        XCTAssertEqual(restored.snapshot.isLowConfidence, source.isLowConfidence)
        XCTAssertEqual(WidgetVitalitySnapshot(restored, calendar: fixture.calendar),
                       WidgetVitalitySnapshot(source, calendar: fixture.calendar))
        let deadline = source.assessedAt.addingTimeInterval(SyncedAssessment.offlineGrace)
        let offlineWidget = WidgetVitalitySnapshot(restored, calendar: fixture.calendar, validUntil: deadline)
        XCTAssertEqual(offlineWidget.expiresAt, deadline)
        XCTAssertEqual(offlineWidget.display(at: deadline), .stale)
    }

    func testAuthorityValidatesAssessmentAndEvidenceTimeAgainstReceiver() throws {
        let source = Fixture.assess([Fixture.sample(.heartRate, 75)], feeling: .unreported, context: .other)
        let assessment = SyncedAssessment(source)
        let state = PhoneState(profile: .default, check: nil, advice: nil, assessment: assessment)
        let packet = SyncPayload(.phone(state), stamp: .init(timestamp: source.assessedAt))
        let bytes = try packet.wireData()
        XCTAssertNoThrow(try SyncPayload.decodeWire(bytes, at: source.assessedAt.addingTimeInterval(-60)))
        XCTAssertThrowsError(try SyncPayload.decodeWire(bytes, at: source.assessedAt.addingTimeInterval(-60.125)))
        XCTAssertThrowsError(try roundTrip(.init(.phone(state), stamp: .init(timestamp: source.assessedAt.addingTimeInterval(-61)))))

        var fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(assessment)) as? [String: Any])
        for field in ["quickCheckSampledAt", "latestDaytimeSampleAt", "latestSampleAt"] {
            // Valid against the sender's envelope and assessment, beyond the receiver's tolerance.
            fields[field] = source.assessedAt.timeIntervalSinceReferenceDate + 15
            let decoded = try JSONDecoder().decode(SyncedAssessment.self, from: JSONSerialization.data(withJSONObject: fields))
            let payload = SyncPayload(.phone(.init(profile: .default, check: nil, advice: nil, assessment: decoded)),
                                      stamp: .init(timestamp: source.assessedAt))
            XCTAssertThrowsError(try SyncPayload.decodeWire(payload.wireData(), at: source.assessedAt.addingTimeInterval(-50)), field)
            fields.removeValue(forKey: field)
        }
    }

    func testWatchUsesSameDayPhoneScoreWithFifteenMinuteOfflineGrace() throws {
        let source = Fixture.assess([Fixture.sample(.heartRate, 75)], feeling: .unreported, context: .other)
        let authority = SyncedAssessment(source)
        func canUse(_ now: Date, reachable: Bool) -> Bool {
            authority.canUse(at: now, calendar: Fixture.calendar, isReachable: reachable, phoneCheck: nil,
                             localCheck: nil, localQuickCheckSampledAt: nil, localQuickCheckID: nil)
        }
        XCTAssertTrue(canUse(source.assessedAt.addingTimeInterval(3_600), reachable: true))
        XCTAssertTrue(canUse(source.assessedAt.addingTimeInterval(900), reachable: false))
        XCTAssertFalse(canUse(source.assessedAt.addingTimeInterval(900.125), reachable: false))
        let tomorrow = try XCTUnwrap(Fixture.calendar.dateInterval(of: .day, for: source.assessedAt)).end
        XCTAssertFalse(canUse(tomorrow, reachable: true))
        XCTAssertTrue(canUse(source.assessedAt.addingTimeInterval(-60), reachable: true))
        XCTAssertFalse(canUse(source.assessedAt.addingTimeInterval(-60.125), reachable: true))
    }

    func testPendingLocalChecksOverrideAuthorityUntilSnapshotAcknowledgesThem() throws {
        let source = Fixture.assess()
        let check = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt), context: source.context, feeling: source.feeling)
        let authority = SyncedAssessment(source, checkID: check.stamp.eventID)
        let newer = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt.addingTimeInterval(55)),
                                   context: .rest, feeling: .tired)
        let unwell = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt), context: .rest, feeling: .unwell)
        let older = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt.addingTimeInterval(-1)),
                                   context: .work, feeling: .great)
        func canUse(_ local: SyncedSelfCheck, phone: SyncedSelfCheck = check) -> Bool {
            authority.canUse(at: source.assessedAt, calendar: Fixture.calendar, isReachable: true,
                             phoneCheck: phone, localCheck: local, localQuickCheckSampledAt: nil, localQuickCheckID: nil)
        }
        XCTAssertTrue(canUse(check))
        XCTAssertTrue(canUse(older))
        XCTAssertFalse(canUse(newer))
        XCTAssertFalse(canUse(unwell))
        XCTAssertFalse(canUse(newer, phone: newer))

        let alerted = SyncedAssessment(Fixture.assess(feeling: .unwell, context: unwell.context), checkID: unwell.stamp.eventID)
        XCTAssertTrue(alerted.canUse(at: source.assessedAt, calendar: Fixture.calendar, isReachable: true,
                                     phoneCheck: unwell, localCheck: unwell, localQuickCheckSampledAt: nil, localQuickCheckID: nil))
        XCTAssertEqual(SafetyGuardrail.alert(for: alerted.snapshot.feeling)?.cautionLevel, .safetyAlert)
    }

    func testPhoneStatePreservesOriginalCheckOrderingWithClippedLegacyTimestamp() throws {
        let source = Fixture.assess()
        let check = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt), context: source.context, feeling: source.feeling)
        let originalTime = source.assessedAt.addingTimeInterval(50)
        let state = PhoneState(profile: .default, check: check, advice: nil,
                               assessment: SyncedAssessment(source, checkID: check.stamp.eventID),
                               checkOrderingTime: originalTime)
        let payload = SyncPayload(.phone(state), stamp: .init(timestamp: source.assessedAt))
        guard case .phone(let decoded) = try SyncPayload.decodeWire(payload.wireData(), at: source.assessedAt).body else {
            return XCTFail("Expected phone state")
        }
        XCTAssertEqual(decoded.check?.stamp.timestamp, source.assessedAt)
        XCTAssertEqual(decoded.orderedCheck?.stamp.timestamp, originalTime)
        XCTAssertEqual(decoded.orderedCheck?.stamp.eventID, check.stamp.eventID)
        let local = SyncedSelfCheck(stamp: .init(timestamp: source.assessedAt.addingTimeInterval(30)),
                                    context: .rest, feeling: .tired)
        XCTAssertTrue(local.supersedes(decoded.check))
        XCTAssertFalse(local.supersedes(decoded.orderedCheck))
        XCTAssertThrowsError(try SyncPayload.decodeWire(payload.wireData(), at: source.assessedAt.addingTimeInterval(-11)))
    }

    func testRepeatedPhoneCheckCannotClearNewWatchAlertWhenPhoneClockIsAhead() {
        let previouslySeen = SyncedSelfCheck(stamp: .init(timestamp: now.addingTimeInterval(40)),
                                             context: .rest, feeling: .normal)
        let alert = SyncedSelfCheck(stamp: .init(timestamp: now), context: .fitness, feeling: .unwell)
        let repeated = PhoneState(profile: .default, check: previouslySeen, advice: nil)
        XCTAssertTrue(previouslySeen.supersedes(alert))
        XCTAssertEqual(repeated.currentWatchCheck(alert, previousPhoneCheck: previouslySeen), alert)
        let followUp = SyncedSelfCheck(stamp: .init(timestamp: now.addingTimeInterval(50)),
                                      context: .rest, feeling: .normal)
        let newState = PhoneState(profile: .default, check: followUp, advice: nil)
        XCTAssertEqual(newState.currentWatchCheck(alert, previousPhoneCheck: previouslySeen), followUp)
    }

    func testWatchUsesLocalDetectionUntilThePhoneAccountsForIt() throws {
        let detection = try XCTUnwrap(QuickCheckSummary(at: Fixture.now.addingTimeInterval(-30), meanBPM: 70,
                                                       peakBPM: 78, standardDeviationBPM: 2, changeBPM: -4))
        let detectionID = UUID()
        let used = Fixture.assess(feeling: .unreported, check: detection, context: .other)
        let replaced = Fixture.assess([Fixture.sample(.heartRate, 80)], feeling: .unreported, check: detection, context: .other)
        let authority = SyncedAssessment(used, quickCheckID: detectionID)
        let confirmed = SyncedAssessment(replaced, quickCheckID: detectionID)
        XCTAssertEqual(authority.quickCheckSampledAt, detection.sampledAt)
        XCTAssertNil(confirmed.quickCheckSampledAt)
        func canUse(_ synced: SyncedAssessment, sampledAt: Date, id: UUID) -> Bool {
            synced.canUse(at: Fixture.now, calendar: Fixture.calendar, isReachable: true,
                          phoneCheck: nil, localCheck: nil, localQuickCheckSampledAt: sampledAt, localQuickCheckID: id)
        }
        XCTAssertTrue(canUse(authority, sampledAt: detection.sampledAt, id: detectionID))
        XCTAssertTrue(canUse(confirmed, sampledAt: detection.sampledAt, id: detectionID))
        XCTAssertFalse(canUse(SyncedAssessment(replaced), sampledAt: detection.sampledAt, id: detectionID))
        XCTAssertTrue(canUse(authority, sampledAt: detection.sampledAt.addingTimeInterval(-1), id: UUID()))
        XCTAssertFalse(canUse(authority, sampledAt: detection.sampledAt.addingTimeInterval(1), id: UUID()))
    }

    func testWatchClockToleranceClampsOnlyTheScoringCopy() throws {
        for drift: TimeInterval in [5, 60, 60.125] {
            let original = Fixture.now.addingTimeInterval(drift)
            let stamp = SyncStamp(timestamp: original)
            let raw = try XCTUnwrap(QuickCheckSummary(at: original, meanBPM: 90, peakBPM: 96,
                                                       standardDeviationBPM: 3, changeBPM: -2))
            let event = SyncedQuickCheck(stamp: stamp, summary: raw)
            let packet = SyncPayload(.quickCheck(raw), stamp: stamp)
            let sampleAheadOfStamp = SyncPayload(.quickCheck(raw), stamp: .init(timestamp: Fixture.now))
            let bytes = try packet.wireData()
            if drift > 60 {
                XCTAssertThrowsError(try SyncPayload.decodeWire(bytes, at: Fixture.now))
                XCTAssertThrowsError(try roundTrip(sampleAheadOfStamp))
                XCTAssertNil(event.summaryForScoring(at: Fixture.now))
                continue
            }
            XCTAssertEqual(try SyncPayload.decodeWire(bytes, at: Fixture.now).stamp, stamp)
            XCTAssertEqual(try roundTrip(sampleAheadOfStamp), sampleAheadOfStamp)
            let clipped = try XCTUnwrap(event.summaryForScoring(at: Fixture.now))
            XCTAssertEqual(clipped.sampledAt, Fixture.now)
            XCTAssertEqual(event.summary.sampledAt, original)
            let snapshot = Fixture.assess([Fixture.sample(.heartRate, 75)], check: clipped)
            XCTAssertEqual(snapshot.quickCheck, clipped)
            XCTAssertNotNil(snapshot.subscores[.daytime])
            XCTAssertTrue(snapshot.evidence.contains { $0.dimension == .daytime && $0.source == .quickCheck })
            XCTAssertFalse(event.supersedes(previousSampledAt: original, previousStamp: stamp))
        }
    }

    func testWatchContextReplaysOriginalEventsAndCanOverlapDirectDelivery() throws {
        let check = SyncedSelfCheck(stamp: .init(timestamp: now.addingTimeInterval(5)), context: .rest, feeling: .unwell)
        let raw = try XCTUnwrap(QuickCheckSummary(at: now, meanBPM: 70, peakBPM: 75,
                                                   standardDeviationBPM: 2, changeBPM: -3))
        let quick = SyncedQuickCheck(stamp: .init(timestamp: now.addingTimeInterval(1)), summary: raw)
        let direct = SyncPayload(.quickCheck(raw), stamp: quick.stamp)
        let unwell = SyncPayload(.selfCheck(context: .rest, feeling: .unwell), stamp: check.stamp)
        for (state, events) in [(WatchState(), []), (.init(quickCheck: quick), [direct]),
                                (.init(selfCheck: check), [unwell]), (.init(quickCheck: quick, selfCheck: check), [unwell, direct])] {
            let packet = SyncPayload(.watch(state), stamp: .init(timestamp: now))
            let decoded = try SyncPayload.decodeWire(packet.wireData(), at: now)
            guard case .watch(let received) = decoded.body else { return XCTFail("Expected Watch state") }
            XCTAssertEqual(received.events, events)
        }
        let retry = SyncedQuickCheck(stamp: quick.stamp, summary: raw)
        XCTAssertFalse(retry.supersedes(previousSampledAt: raw.sampledAt, previousStamp: quick.stamp))
        XCTAssertFalse(check.supersedes(check))
        XCTAssertFalse(SyncedSelfCheck(stamp: .init(timestamp: now), context: .rest, feeling: .normal).supersedes(check))
    }

    func testMergesPhoneDaysWithLocalDaysAndPreservesLocalCheckScore() throws {
        let yesterday = now.addingTimeInterval(-86_400)
        let older = now.addingTimeInterval(-8 * 86_400)
        func daily(_ date: Date, _ score: Int) throws -> SyncedDailyScore {
            try XCTUnwrap(SyncedDailyScore(date: date, score: score))
        }
        let id = UUID()
        let localOnly = SyncedCheckRecord(id: UUID(), date: now, context: .work, feeling: .tired, score: nil)
        let local = SyncedHistory(daily: try [daily(older, 90), daily(yesterday, 68), daily(now, 80)],
                                  checks: [.init(id: id, date: yesterday, context: .rest, feeling: .normal, score: 62),
                                           localOnly])
        let phone = SyncedHistory(daily: try [daily(now.addingTimeInterval(-30), 71)],
                                  checks: [.init(id: id, date: yesterday, context: .rest, feeling: .normal,
                                                 score: 75, tags: ["咖啡"])])
        let merged = phone.merging(local: local, at: now, calendar: Fixture.calendar)
        XCTAssertEqual(merged.daily.map(\.score), [68, 71])
        XCTAssertEqual(merged.checks.map(\.id), [localOnly.id, id])
        XCTAssertEqual(merged.checks.last?.score, 62)
        XCTAssertEqual(merged.checks.last?.tags, ["咖啡"])
    }
}
