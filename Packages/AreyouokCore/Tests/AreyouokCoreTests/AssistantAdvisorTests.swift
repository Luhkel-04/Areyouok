import XCTest
@testable import AreyouokCore

private struct Consent: HealthDataPrivacyConsentManager {
    let granted: Bool
    func allowsSendingHealthSummary() async -> Bool { granted }
}

private actor Provider: MetricsAnalysisProvider, ImprovementPlanProvider {
    private(set) var calls = 0
    private(set) var windowDays: Int?

    func metricsResponse(for summary: AdvisorSummary, language: AppLanguage) -> String {
        calls += 1
        return Self.analysis
    }

    func planResponse(for summary: AdvisorSummary, horizon: ImprovementPlanHorizon, trend: TrendSummary?, language: AppLanguage) -> String {
        calls += 1
        windowDays = trend?.windowDays
        return Self.plan(horizon)
    }

    static let analysis = #"{"overview":" 平稳 ","strengths":"睡眠接近平时","signalsToWatch":"留意负荷","completenessNote":"日内样本较少"}"#
    static func plan(_ horizon: ImprovementPlanHorizon) -> String {
        """
        {"horizon":"\(horizon.rawValue)","headline":" 留出休息 ","diagnosis":"近期负荷偏高","actionSteps":[" 先休息 ","再自查"],
         "focusNote":"留意体感","confidenceNote":"依据有限","cautionLevel":"paceDown"}
        """
    }
}

private struct CancelledProvider: MetricsAnalysisProvider, ImprovementPlanProvider {
    func metricsResponse(for summary: AdvisorSummary, language: AppLanguage) async throws -> String {
        withUnsafeCurrentTask { $0?.cancel() }
        return Provider.analysis
    }

    func planResponse(for summary: AdvisorSummary, horizon: ImprovementPlanHorizon, trend: TrendSummary?, language: AppLanguage) async throws -> String {
        withUnsafeCurrentTask { $0?.cancel() }
        return Provider.plan(horizon)
    }
}

final class AssistantAdvisorTests: XCTestCase {
    private var current: VitalitySnapshot {
        Fixture.assess([Fixture.sample(.heartRate, 75)], feeling: .tired, context: .other)
    }

    private func trend(_ count: Int, window: Int = 14) -> TrendSummary {
        let check = TrendDaySummary.Check(context: .work, feeling: .normal, tags: ["午睡", "姓名与地址"])
        return TrendSummary(windowDays: window, days: (0..<count).map {
            .init(daysAgo: $0, score: 80, nightGateActive: false, sleepScore: 70, nightVitalsScore: 80,
                  daytimeScore: 75, scoringModel: .adaptiveThreeDimension, checks: [check])
        })
    }

    func testBothPromptsStripUserContextAndAbsoluteIdentifiers() throws {
        let history = RecentCheckSummary(daysAgo: 1, context: .work, feeling: .tired, score: 80, tags: ["咖啡"])
        let summary = AdvisorSummary(current, userNote: "熬夜", recentChecks: [history], customContext: "私密活动")
        XCTAssertNotNil(summary.userNote)
        XCTAssertNotNil(summary.customContext)
        XCTAssertNotNil(summary.recentChecks)
        let metrics = try MetricsAnalysisPrompt.build(summary)
        let short = try ImprovementPlanPrompt.build(summary: summary, horizon: .shortTerm, trend: trend(3))
        let long = try ImprovementPlanPrompt.build(summary: summary, horizon: .longTerm, trend: trend(3))
        for prompt in [metrics, short, long] {
            for key in ["userNote", "customContext", "recentChecks", "熬夜", "私密活动", "咖啡", "姓名与地址",
                        "personalCenter", "sampledAt", "assessedAt", "birthDate", "bodyMass", "height", "exactAge"] {
                XCTAssertFalse(prompt.contains(key), key)
            }
            for key in ["\"subscores\"", "\"minutesAgo\"", "\"effectiveWeights\"", "\"feeling\""] {
                XCTAssertTrue(prompt.contains(key), key)
            }
        }
        XCTAssertFalse(short.contains("\"daysAgo\""))
        XCTAssertFalse(metrics.contains("午睡"))
        for key in ["\"daysAgo\"", "\"nightGateActive\"", "\"sleepScore\"", "午睡"] {
            XCTAssertTrue(long.contains(key), key)
        }
    }

    func testMetricsValidatesPlainFencedAndIncompleteJSON() throws {
        let expected = try MetricsAnalysisService.resolve(Provider.analysis, for: current)
        XCTAssertEqual(expected.overview, "平稳")
        XCTAssertEqual(expected, try MetricsAnalysisService.resolve("  ```json\r\n" + Provider.analysis + "\r\n```", for: current))
        for reply in ["{}", "不是 JSON", Provider.analysis.replacingOccurrences(of: "睡眠接近平时", with: "  ")] {
            XCTAssertThrowsError(try MetricsAnalysisService.resolve(reply, for: current)) {
                XCTAssertEqual($0 as? MetricsAnalysisError, .invalidResponse)
            }
        }
    }

    func testPlanValidatesHorizonActionsCautionAndFencedJSON() throws {
        let reply = Provider.plan(.shortTerm)
        let result = try ImprovementPlanService.resolve("```json\n" + reply + "\n```", for: current, horizon: .shortTerm)
        XCTAssertEqual(result.headline, "留出休息")
        XCTAssertEqual(result.actionSteps, ["先休息", "再自查"])
        let bad = [("shortTerm", "longTerm"), (" 先休息 ", " "), (#"[" 先休息 ","再自查"]"#, "[]"),
                   ("留意体感", ""), ("paceDown", "unknown"), ("actionSteps", "steps")]
        for (original, replacement) in bad {
            XCTAssertThrowsError(try ImprovementPlanService.resolve(reply.replacingOccurrences(of: original, with: replacement),
                                                                    for: current, horizon: .shortTerm)) {
                XCTAssertEqual($0 as? ImprovementPlanError, .invalidResponse)
            }
        }
        XCTAssertThrowsError(try ImprovementPlanService.resolve(reply.replacingOccurrences(of: "paceDown", with: "safetyAlert"),
                                                                for: current, horizon: .shortTerm)) {
            XCTAssertEqual($0 as? ImprovementPlanError, .safetyAlert)
        }
    }

    func testPlanRejectsStrenuousActionEvenWithNormalCaution() {
        let reply = Provider.plan(.shortTerm).replacingOccurrences(of: "paceDown", with: "normal")
        for instruction in ["现在进行高强度间歇训练", "跑五组冲刺", "Do HIIT now"] {
            XCTAssertThrowsError(try ImprovementPlanService.resolve(reply.replacingOccurrences(of: "先休息", with: instruction),
                                                                    for: current, horizon: .shortTerm)) {
                XCTAssertEqual($0 as? ImprovementPlanError, .unsafeAdvice)
            }
        }
    }

    func testLateRepliesAreDiscardedAfterCancellation() async {
        let consent = Consent(granted: true)
        let input = current
        let analysis = Task { try await MetricsAnalysisService.evaluate(input, provider: CancelledProvider(), consent: consent) }
        let plan = Task { try await ImprovementPlanService.evaluate(input, horizon: .shortTerm, provider: CancelledProvider(),
                                                                   consent: consent) }
        do { _ = try await analysis.value; XCTFail("Accepted a cancelled analysis") }
        catch { XCTAssertTrue(error is CancellationError) }
        do { _ = try await plan.value; XCTFail("Accepted a cancelled plan") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testSparseHistoryCannotProduceUnsupportedTrainingCycle() throws {
        let step = "今天记录一次体感和活动场景，留意休息前后的变化。"
        let reply = Provider.plan(.longTerm).replacingOccurrences(of: #"[" 先休息 ","再自查"]"#, with: #"[""# + step + #""]"#)
        for summary in [nil, trend(0), trend(1), trend(2)] {
            let plan = try ImprovementPlanService.resolve(reply, for: current, horizon: .longTerm, trend: summary)
            XCTAssertTrue(plan.confidenceNote.contains("不足 3 天"))
            XCTAssertEqual(plan.actionSteps, [step])
            XCTAssertThrowsError(try ImprovementPlanService.resolve(reply.replacingOccurrences(of: step, with: "增加训练强度"),
                                                                    for: current, horizon: .longTerm, trend: summary))
            let prompt = try ImprovementPlanPrompt.build(summary: AdvisorSummary(current), horizon: .longTerm, trend: summary)
            XCTAssertTrue(prompt.contains(step))
        }
        let complete = try ImprovementPlanService.resolve(Provider.plan(.longTerm), for: current, horizon: .longTerm, trend: trend(3))
        XCTAssertEqual(complete.headline, "留出休息")
    }

    func testBothServicesEnforceSafetyScoreAndConsentBeforeProviderAndSafetyAtResolution() async {
        let provider = Provider()
        let unwell = Fixture.assess(feeling: .unwell)
        let conditions: [(VitalitySnapshot, Bool, MetricsAnalysisError, ImprovementPlanError)] = [
            (unwell, false, .safetyAlert, .safetyAlert), (Fixture.assess(), true, .missingScore, .missingScore),
            (current, false, .consentRequired, .consentRequired)
        ]
        for (snapshot, granted, metricsError, planError) in conditions {
            let consent = Consent(granted: granted)
            do {
                _ = try await MetricsAnalysisService.evaluate(snapshot, provider: provider, consent: consent)
                XCTFail("Expected metrics gate")
            } catch { XCTAssertEqual(error as? MetricsAnalysisError, metricsError) }
            for horizon in ImprovementPlanHorizon.allCases {
                do {
                    _ = try await ImprovementPlanService.evaluate(snapshot, horizon: horizon, provider: provider, consent: consent)
                    XCTFail("Expected plan gate")
                } catch { XCTAssertEqual(error as? ImprovementPlanError, planError) }
            }
        }
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
        XCTAssertThrowsError(try MetricsAnalysisService.resolve(Provider.analysis, for: unwell)) {
            XCTAssertEqual($0 as? MetricsAnalysisError, .safetyAlert)
        }
        XCTAssertThrowsError(try ImprovementPlanService.resolve(Provider.plan(.shortTerm), for: unwell, horizon: .shortTerm)) {
            XCTAssertEqual($0 as? ImprovementPlanError, .safetyAlert)
        }
    }

    func testAuthorizedRequestsUseOnlySelectedHistoryAndRejectUnknownWindow() async throws {
        let provider = Provider()
        let consent = Consent(granted: true)
        _ = try await MetricsAnalysisService.evaluate(current, provider: provider, consent: consent)
        _ = try await ImprovementPlanService.evaluate(current, horizon: .shortTerm, trend: trend(3), provider: provider, consent: consent)
        let shortWindow = await provider.windowDays
        XCTAssertNil(shortWindow)
        for days in [7, 14] {
            _ = try await ImprovementPlanService.evaluate(current, horizon: .longTerm, trend: trend(3, window: days),
                                                          provider: provider, consent: consent)
            let window = await provider.windowDays
            XCTAssertEqual(window, days)
        }
        do {
            _ = try await ImprovementPlanService.evaluate(current, horizon: .longTerm, trend: trend(3, window: 90),
                                                          provider: provider, consent: consent)
            XCTFail("Unsupported window")
        } catch { XCTAssertEqual(error as? ImprovementPlanError, .unsupportedWindow) }
        let calls = await provider.calls
        XCTAssertEqual(calls, 4)
    }

    func testInboxRoundTripsAllFiveResultsWithMetadataAndOptionalScore() throws {
        let advice = LocalAdvisor.advice(for: current)
        let decision = DecisionAdvice(verdict: .modify, reason: "负荷较高", suggestion: "先散步", cautionLevel: .paceDown)
        let analysis = try MetricsAnalysisService.resolve(Provider.analysis, for: current)
        let short = try ImprovementPlanService.resolve(Provider.plan(.shortTerm), for: current, horizon: .shortTerm)
        let long = try ImprovementPlanService.resolve(Provider.plan(.longTerm), for: current, horizon: .longTerm, trend: trend(3))
        let payloads: [AIInboxRecord.Payload] = [.interpretation(advice: advice), .decision(question: "散步可以吗？", advice: decision),
                                                  .metricsAnalysis(result: analysis), .improvementPlan(plan: short, windowDays: nil),
                                                  .improvementPlan(plan: long, windowDays: 7)]
        var records = payloads.map { AIInboxRecord(createdAt: Fixture.now, scoreAtCreation: nil, payload: $0) }
        records[2].isStarred = true
        let decoded = try JSONDecoder().decode([AIInboxRecord].self, from: JSONEncoder().encode(records))
        XCTAssertEqual(decoded, records)
        XCTAssertEqual(decoded.map(\.kind), [.interpretation, .decision, .metricsAnalysis, .improvementPlan, .improvementPlan])
        XCTAssertEqual(decoded[1].title, "散步可以吗？")
        XCTAssertTrue(decoded[2].isStarred)
    }
}
