import XCTest
import AreyouokCore

final class AssessmentRecordsTests: XCTestCase {
    private struct HistoryFixture: Codable {
        var daily: [DailyAssessment]
        var checks: [SelfCheckRecord]
    }

    func testLegacyHistoryDecodesWithoutNewFields() throws {
        let legacy = """
        {
          "daily": [{"date":123456,"score":81}],
          "checks": [
            {"id":"11111111-1111-1111-1111-111111111111","date":123456,"context":"work","feeling":"tired","score":81},
            {"id":"22222222-2222-2222-2222-222222222222","date":123457,"context":"rest","feeling":"unreported"}
          ]
        }
        """
        let history = try JSONDecoder().decode(HistoryFixture.self, from: Data(legacy.utf8))
        let day = try XCTUnwrap(history.daily.first)
        XCTAssertEqual(day.score, 81)
        XCTAssertEqual(day.date, Date(timeIntervalSinceReferenceDate: 123456))
        XCTAssertNil(day.morningBase)
        XCTAssertNil(day.intradayDelta)
        XCTAssertNil(day.nightGateActive)
        XCTAssertNil(day.sleepScore)
        XCTAssertNil(day.nightVitalsScore)
        let check = try XCTUnwrap(history.checks.first)
        XCTAssertEqual(check.context, .work)
        XCTAssertEqual(check.feeling, .tired)
        XCTAssertEqual(check.score, 81)
        XCTAssertNil(check.note)
        XCTAssertNil(check.tags)
        XCTAssertNil(check.morningBase)
        XCTAssertNil(check.intradayDelta)
        XCTAssertNil(history.checks.last?.score)
    }

    func testHistoryRoundTripPreservesNoteAndLayeredScores() throws {
        let day = DailyAssessment(date: Fixture.now, score: 79, morningBase: 81, intradayDelta: -2,
                                  nightGateActive: true, sleepScore: 90, nightVitalsScore: 75)
        let check = SelfCheckRecord(id: UUID(), date: Fixture.now, context: .work, feeling: .tired, score: 79,
                                   note: "  熬夜\n原文留在这里", tags: ["熬夜"], morningBase: 81, intradayDelta: -2)
        let data = try JSONEncoder().encode(HistoryFixture(daily: [day], checks: [check]))
        let history = try JSONDecoder().decode(HistoryFixture.self, from: data)
        XCTAssertEqual(history.daily.first?.morningBase, 81)
        XCTAssertEqual(history.daily.first?.intradayDelta, -2)
        XCTAssertEqual(history.daily.first?.nightGateActive, true)
        XCTAssertEqual(history.daily.first?.sleepScore, 90)
        XCTAssertEqual(history.daily.first?.nightVitalsScore, 75)
        XCTAssertEqual(history.checks.first?.id, check.id)
        XCTAssertEqual(history.checks.first?.note, check.note)
        XCTAssertEqual(history.checks.first?.tags, ["熬夜"])
        XCTAssertEqual(history.checks.first?.morningBase, 81)
        XCTAssertEqual(history.checks.first?.intradayDelta, -2)
    }
}
