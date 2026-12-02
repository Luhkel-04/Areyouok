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
        for body in [SyncPayload.Body.quickCheck(summary), .phone(state), .receipt(stamp.eventID),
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
        XCTAssertThrowsError(try roundTrip(SyncPayload(.quickCheck(q), stamp: .init(timestamp: now.addingTimeInterval(-1)))))
    }

    func testHeadlineBoundToCheckLevelAndTime() throws {
        let check = SyncedSelfCheck(stamp: .init(timestamp: now), context: .rest, feeling: .normal)
        let advice = VitalityAdvice(headline: "留意节奏", summary: "说明", actionAdvice: ["休息"],
                                    keyDrivers: [], cautionLevel: .paceDown, dataConfidenceNote: "近期样本")
        let title = try XCTUnwrap(SyncedHeadline(advice: advice, level: .good, check: check, at: now))
        let state = PhoneState(profile: .default, check: check, advice: title)
        XCTAssertEqual(try roundTrip(.init(.phone(state), stamp: .init(timestamp: now))).body, .phone(state))
        let cal = Calendar(identifier: .gregorian)
        XCTAssertTrue(title.matches(level: .good, check: check, at: now, calendar: cal))
        XCTAssertFalse(title.matches(level: .rest, check: check, at: now, calendar: cal))
        XCTAssertFalse(title.matches(level: .good, check: check, at: now.addingTimeInterval(3600), calendar: cal))
        XCTAssertFalse(title.matches(level: .good, check: .init(context: .rest, feeling: .normal), at: now, calendar: cal))
        XCTAssertNil(SyncedHeadline(advice: advice, level: .good, check: .init(context: .rest, feeling: .unwell), at: now))
        XCTAssertNil(SyncedHeadline(advice: advice, level: .good, check: .init(context: .rest, feeling: .unreported), at: now))
    }
}
