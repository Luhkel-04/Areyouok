import XCTest
@testable import AreyouokCore

private struct TrendConsent: HealthDataPrivacyConsentManager {
    let granted: Bool
    func allowsSendingHealthSummary() async -> Bool { granted }
}

private actor TrendProvider: TrendAdvisorProvider {
    let reply: String
    private(set) var received: [TrendSummary] = []

    init(_ reply: String) { self.reply = reply }

    func response(for summary: TrendSummary, language: AppLanguage) async throws -> String {
        received.append(summary)
        return reply
    }
}

final class TrendAdvisorTests: XCTestCase {
    private let reply = #"{"headline":"  白天负荷偏高  ","patternSummary":"晨间底盘接近，日内修正多次为负。记录有间隔。","weeklyAdvice":"把高强度安排错开一天。","confidenceNote":"仅依据 3 天记录。"}"#
    private var days: [TrendDaySummary] {
        [0, 2, 5].map { TrendDaySummary(daysAgo: $0, score: 72) }
    }

    func testOutboundSchemaUsesRelativeDaysAndShareableCheckFieldsOnly() throws {
        let check = TrendDaySummary.Check(context: .work, feeling: .tired,
                                          tags: ["张三", "2026-12-01", "熬夜", "咖啡", "随口记原文"])
        let today = TrendDaySummary(daysAgo: 0, score: 72, morningBase: 83, intradayDelta: -11,
                                    nightGateActive: true, sleepScore: 80, nightVitalsScore: 85, checks: [check])
        let adaptive = TrendDaySummary(daysAgo: 2, score: 63, nightGateActive: false, sleepScore: 76,
                                       nightVitalsScore: 78, daytimeScore: 37.25, scoringModel: .adaptiveThreeDimension)
        let summary = TrendSummary(windowDays: 7, days: [today, adaptive, days[2]])
        let data = try JSONEncoder().encode(summary)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["windowDays", "days"])
        let encodedDays = try XCTUnwrap(object["days"] as? [[String: Any]])
        XCTAssertEqual(encodedDays.compactMap { $0["daysAgo"] as? Int }, [5, 2, 0])
        XCTAssertEqual(Set(try XCTUnwrap(encodedDays.last).keys),
                       ["daysAgo", "score", "morningBase", "intradayDelta", "nightGateActive", "sleepScore", "nightVitalsScore", "checks"])
        XCTAssertEqual(Set(try XCTUnwrap(encodedDays.first).keys), ["daysAgo", "score", "checks"])
        XCTAssertEqual(Set(encodedDays[1].keys),
                       ["daysAgo", "score", "nightGateActive", "sleepScore", "nightVitalsScore", "daytimeScore", "scoringModel", "checks"])
        XCTAssertEqual(encodedDays[1]["scoringModel"] as? String, "aPlus")
        XCTAssertEqual(encodedDays[1]["daytimeScore"] as? Double, 37.25)
        let checks = try XCTUnwrap(encodedDays.last?["checks"] as? [[String: Any]])
        let encodedCheck = try XCTUnwrap(checks.first)
        XCTAssertEqual(Set(encodedCheck.keys), ["context", "feeling", "tags"])
        XCTAssertEqual(encodedCheck["tags"] as? [String], ["熬夜", "咖啡"])
        let prompt = try TrendPrompt.build(summary)
        XCTAssertTrue(prompt.contains(SafetyGuardrail.disclaimer))
        XCTAssertTrue(prompt.contains("不能把间隔的记录当成连续天数"))
        XCTAssertTrue(prompt.contains("不能把跨评分版本的变化直接当作身体状态变化"))
        for privateField in ["张三", "2026-12-01", "随口记原文", "\"note\"", "\"date\"", "\"id\""] {
            XCTAssertFalse(prompt.contains(privateField))
        }
    }

    func testColdStartCountsDistinctInWindowValidDaysBeforeCallingProvider() async {
        let provider = TrendProvider(reply)
        let input = days.prefix(2) + [
            TrendDaySummary(daysAgo: 2, score: 80), TrendDaySummary(daysAgo: 7, score: 80),
            TrendDaySummary(daysAgo: -1, score: 80), TrendDaySummary(daysAgo: 3, score: 101)
        ]
        let summary = TrendSummary(windowDays: 7, days: Array(input))
        XCTAssertEqual(summary.days.count, 2)
        XCTAssertThrowsError(try TrendPrompt.build(summary)) { XCTAssertEqual($0 as? TrendError, .insufficientDays) }
        do {
            _ = try await TrendService.evaluate(summary, provider: provider, consent: TrendConsent(granted: true))
            XCTFail("Provider should have been blocked")
        } catch {
            XCTAssertEqual(error as? TrendError, .insufficientDays)
        }
        let calls = await provider.received
        XCTAssertTrue(calls.isEmpty)
    }

    func testHealthSummaryConsentAndSupportedWindow() async throws {
        let provider = TrendProvider(reply)
        let valid = TrendSummary(windowDays: 14, days: days)
        for (summary, consent, expected) in [
            (valid, false, TrendError.consentRequired),
            (TrendSummary(windowDays: 30, days: days), true, .unsupportedWindow)
        ] {
            do {
                _ = try await TrendService.evaluate(summary, provider: provider, consent: TrendConsent(granted: consent))
                XCTFail("Provider should have been blocked")
            } catch {
                XCTAssertEqual(error as? TrendError, expected)
            }
        }
        let blocked = await provider.received
        XCTAssertTrue(blocked.isEmpty)
        let insight = try await TrendService.evaluate(valid, provider: provider, consent: TrendConsent(granted: true))
        XCTAssertEqual(insight.headline, "白天负荷偏高")
        let calls = await provider.received
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.windowDays, 14)
    }

    func testInsightParserAcceptsJSONAndFencesAndRejectsInvalidFields() throws {
        let plain = try TrendService.resolve(reply)
        XCTAssertEqual(plain, try TrendService.resolve("  ```json\r\n" + reply + "\r\n```  "))
        XCTAssertEqual(plain.weeklyAdvice, "把高强度安排错开一天。")
        XCTAssertEqual(plain, try JSONDecoder().decode(TrendInsight.self, from: JSONEncoder().encode(plain)))
        for invalid in [
            "{}", "自然语言",
            reply.replacingOccurrences(of: "白天负荷偏高", with: ""),
            reply.replacingOccurrences(of: "晨间底盘接近，日内修正多次为负。记录有间隔。", with: " "),
            reply.replacingOccurrences(of: "\"weeklyAdvice\"", with: "\"advice\""),
            reply.replacingOccurrences(of: "\"仅依据 3 天记录。\"", with: "false")
        ] {
            XCTAssertThrowsError(try TrendService.resolve(invalid)) { XCTAssertEqual($0 as? TrendError, .invalidResponse) }
        }
    }
}
