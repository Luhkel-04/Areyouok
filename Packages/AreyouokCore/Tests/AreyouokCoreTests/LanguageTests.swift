import XCTest
@testable import AreyouokCore

final class LanguageTests: XCTestCase {
    func testSwitchingTheSameSnapshotPreservesSafetyAndScore() {
        let input = [Fixture.sample(.heartRate, 72)]
        let snapshot = Fixture.assess(input)
        XCTAssertNotEqual(LocalAdvisor.advice(for: snapshot, language: .en).headline,
                          LocalAdvisor.advice(for: snapshot, language: .zhHans).headline)
        let unwell = Fixture.assess(input, feeling: .unwell)
        for language in [AppLanguage.zhHans, .en, .zhHans] {
            let result = AdvisorService.resolve("{}", for: unwell, language: language)
            XCTAssertEqual(result, SafetyGuardrail.alert(for: .unwell, language: language))
            XCTAssertEqual(result.cautionLevel, .safetyAlert)
            XCTAssertTrue(language.accepts(prose: [result.headline, result.summary,
                SafetyGuardrail.disclaimer(in: language)] + result.actionAdvice))
        }
    }

    func testEnglishFocusIsRenderedOnDeviceAndWrongLanguageIsRejected() throws {
        let snapshot = Fixture.assess([Fixture.sample(.heartRate, 72)], feeling: .unreported)
        let reply = AdvisorService.resolve(#"{"focus":"daytime","headline":"旧标题"}"#, for: snapshot, language: .en)
        XCTAssertTrue(reply.headline.contains("Daytime"))
        XCTAssertTrue(AppLanguage.en.accepts(prose: [reply.summary, reply.headline]))
        let wrong = #"{"headline":"旧标题","patternSummary":"旧记录","weeklyAdvice":"休息","confidenceNote":"数据有限"}"#
        XCTAssertThrowsError(try TrendService.resolve(wrong, language: .en))
    }

    func testDualLanguageAllowlistAndPrivacy() {
        XCTAssertEqual(SelfCheckNote.deidentified("Alex had COFFEE. 午睡", language: .en), "coffee, nap")
        XCTAssertEqual(SelfCheckNote.displayTags(["咖啡", "prolonged sitting", "private name"], in: .en),
                       ["coffee", "prolonged sitting"])
        XCTAssertEqual(SelfCheckNote.displayTags(["coffee", "nap"], in: .zhHans), ["咖啡", "午睡"])
        for note in ["no coffee", "didn’t nap", "might try running", "coffeehouse", "没有咖啡"] {
            XCTAssertNil(SelfCheckNote.deidentified(note, language: .en), note)
        }
    }

    func testAllFiveTasksSpecifyEnglishAndPreserveTheirProtocols() throws {
        let summary = AdvisorSummary(Fixture.assess([Fixture.sample(.heartRate, 72)]))
        let trend = TrendSummary(windowDays: 7, days: (0..<3).map { .init(daysAgo: $0, score: 75) })
        let tasks = try [
            (AdvisorPrompt.build(summary, language: .en), "cautionLevel"),
            (DecisionPrompt.build(summary: summary, question: "Can I walk?", language: .en), "verdict"),
            (TrendPrompt.build(trend, language: .en), "patternSummary"),
            (MetricsAnalysisPrompt.build(summary, language: .en), "completenessNote"),
            (ImprovementPlanPrompt.build(summary: summary, horizon: .longTerm, trend: trend, language: .en), "actionSteps")
        ]
        for (prompt, field) in tasks {
            XCTAssertTrue(prompt.contains("plain English"))
            XCTAssertTrue(prompt.contains(field))
            XCTAssertNil(prompt.range(of: #"\p{Han}"#, options: .regularExpression))
        }
        XCTAssertTrue(HealthCommunicationStyle.systemPrompt(in: .en).contains("seek"))
        XCTAssertTrue(HealthCommunicationStyle.systemPrompt(in: .zhHans).contains("必要时就医"))
    }

    func testEnglishSparsePlanUsesMatchingVerbatimStepsAndRejectsStrenuousAdvice() throws {
        let snapshot = Fixture.assess([Fixture.sample(.heartRate, 72)])
        let prompt = try ImprovementPlanPrompt.build(summary: AdvisorSummary(snapshot), horizon: .longTerm,
                                                     trend: nil, language: .en)
        let step = "Set aside some quiet time to rest, then check in again."
        XCTAssertTrue(prompt.contains(step))
        let reply = #"{"horizon":"longTerm","headline":"Rest","diagnosis":"Limited data","actionSteps":["STEP"],"focusNote":"Check in","confidenceNote":"Few records","cautionLevel":"paceDown"}"#
        let plan = try ImprovementPlanService.resolve(reply.replacingOccurrences(of: "STEP", with: step), for: snapshot,
                                                      horizon: .longTerm, language: .en)
        XCTAssertTrue(plan.confidenceNote.contains("three days"))
        XCTAssertThrowsError(try ImprovementPlanService.resolve(reply.replacingOccurrences(of: "STEP", with: "Sprint now"),
                                                                for: snapshot, horizon: .longTerm, language: .en))
    }

    func testLegacyInboxWithoutLanguageKeepsOriginalContent() throws {
        let advice = LocalAdvisor.advice(for: Fixture.assess())
        let record = AIInboxRecord(scoreAtCreation: nil, payload: .interpretation(advice: advice))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json.removeValue(forKey: "language")
        let legacy = try JSONDecoder().decode(AIInboxRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.language)
        XCTAssertEqual(legacy.payload, record.payload)
        XCTAssertEqual(legacy.id, record.id)
    }
}
