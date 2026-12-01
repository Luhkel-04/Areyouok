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
            {"id":"22222222-2222-2222-2222-222222222222","date":123457,"context":"other","feeling":"unreported"}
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
        XCTAssertEqual(history.checks.last?.context, .other)
        XCTAssertNil(history.checks.last?.customContext)
        XCTAssertNil(check.tags)
        XCTAssertNil(check.morningBase)
        XCTAssertNil(check.intradayDelta)
        XCTAssertNil(history.checks.last?.score)
    }

    func testHistoryRoundTripPreservesBothScoringVersions() throws {
        let legacy = """
        {
          "daily": [{"date":123456,"score":79,"morningBase":81,"intradayDelta":-2,
                     "nightGateActive":true,"sleepScore":90,"nightVitalsScore":75}],
          "checks": [{"id":"11111111-1111-1111-1111-111111111111","date":123456,"context":"other",
                      "feeling":"great","score":79,"customContext":"通勤","note":"熬夜","tags":["熬夜"],
                      "morningBase":81,"intradayDelta":-2}]
        }
        """
        var history = try JSONDecoder().decode(HistoryFixture.self, from: Data(legacy.utf8))
        XCTAssertEqual(history.daily.first?.morningBase, 81)
        XCTAssertEqual(history.daily.first?.intradayDelta, -2)
        XCTAssertEqual(history.daily.first?.nightGateActive, true)
        XCTAssertEqual(history.daily.first?.sleepScore, 90)
        XCTAssertEqual(history.daily.first?.nightVitalsScore, 75)
        XCTAssertEqual(history.checks.first?.customContext, "通勤")
        XCTAssertEqual(history.checks.first?.feeling, .great)
        XCTAssertEqual(history.checks.first?.note, "熬夜")
        XCTAssertEqual(history.checks.first?.tags, ["熬夜"])
        XCTAssertEqual(history.checks.first?.morningBase, 81)
        XCTAssertEqual(history.checks.first?.intradayDelta, -2)
        XCTAssertNil(history.daily.first?.daytimeScore)
        XCTAssertNil(history.daily.first?.scoringModel)
        let day = DailyAssessment(date: Fixture.now, score: 63, nightGateActive: false, sleepScore: 76,
                                  nightVitalsScore: 78, daytimeScore: 37.25, scoringModel: .adaptiveThreeDimension)
        let check = SelfCheckRecord(id: UUID(), date: Fixture.now, context: .other, feeling: .normal, score: 63,
                                    note: "原文留在这里\n", sleepScore: 76, nightVitalsScore: 78,
                                    daytimeScore: 37.25, scoringModel: .adaptiveThreeDimension)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let legacyData = try encoder.encode(history)
        history.daily.append(day)
        history.checks.append(check)
        let roundTrip = try JSONDecoder().decode(HistoryFixture.self, from: encoder.encode(history))
        XCTAssertEqual(roundTrip.daily.last?.daytimeScore, 37.25)
        XCTAssertEqual(roundTrip.checks.last?.daytimeScore, 37.25)
        XCTAssertEqual(roundTrip.daily.last?.scoringModel, .adaptiveThreeDimension)
        XCTAssertEqual(roundTrip.checks.last?.scoringModel, .adaptiveThreeDimension)
        XCTAssertEqual(roundTrip.checks.last?.note, check.note)
        XCTAssertNil(roundTrip.daily.last?.intradayDelta)
        XCTAssertEqual(try encoder.encode(HistoryFixture(daily: Array(roundTrip.daily.prefix(1)),
                                                         checks: Array(roundTrip.checks.prefix(1)))), legacyData)
    }

    func testCustomContextOnlyPersistsForOtherAndIsLimitedTo20Characters() throws {
        let activity = String(repeating: "🧑‍💻", count: 21)
        for (context, input, expected): (ActivityContext, String, String?) in [
            (.other, " \(activity)\n ", String(activity.prefix(20))),
            (.other, " \n ", nil),
            (.work, "通勤", nil)
        ] {
            let check = SelfCheckRecord(id: UUID(), date: Fixture.now, context: context, feeling: .great,
                                        score: nil, customContext: input)
            let data = try JSONEncoder().encode(check)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(fields["customContext"] as? String, expected)
            XCTAssertEqual(check.customContext, expected)
        }
    }
}
