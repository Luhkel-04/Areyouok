import XCTest
@testable import AreyouokCore

private struct Consent: HealthDataPrivacyConsentManager {
    let granted: Bool
    func allowsSendingHealthSummary() async -> Bool { granted }
}

private actor Provider: VitalityAdvisorProvider {
    var calls = 0
    let output: Result<String, URLError>
    init(_ output: Result<String, URLError>) { self.output = output }
    func response(for summary: AdvisorSummary) async throws -> String {
        calls += 1
        return try output.get()
    }
}

final class AdviceTests: XCTestCase {
    private let json = """
    {"headline":"状态平稳","summary":"结合当下体感活动。","actionAdvice":["量力而行。"],"keyDrivers":[],
     "cautionLevel":"normal","dataConfidenceNote":"部分数据缺失。"}
    """
    private let pulse = Fixture.sample(.heartRate, 75)
    func testExplicitConsentAndValidStructuredReply() async {
        let provider = Provider(.success(json))
        let advice = await AdvisorService.advice(for: Fixture.assess([pulse]), provider: provider, consent: Consent(granted: true))
        XCTAssertEqual(advice.headline, "状态平稳")
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
    }
    func testGuardBlocksEveryReturnedTextFieldDespiteHighScore() throws {
        let snapshot = Fixture.assess([Fixture.sample(.hrvRMSSD, 80, night: true)], feeling: .unwell)
        let unsafe = json.replacingOccurrences(of: "量力而行。", with: "继续高强度运动")
        let result = AdvisorService.resolve(unsafe, for: snapshot)
        XCTAssertEqual(snapshot.level, .peak)
        XCTAssertEqual(result, SafetyGuardrail.alert(for: .unwell))
        XCTAssertEqual(result.cautionLevel, .safetyAlert)
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(result), as: UTF8.self).contains("高强度"))
    }
    func testGuardShortCircuitsBeforeNetworkWithAndWithoutSamples() async {
        let provider = Provider(.success(json))
        for samples in [[], [pulse]] {
            let advice = await AdvisorService.advice(for: Fixture.assess(samples, feeling: .unwell),
                                                    provider: provider, consent: Consent(granted: true))
            XCTAssertEqual(advice.cautionLevel, .safetyAlert)
            XCTAssertTrue(advice.actionAdvice.joined().contains("医疗帮助"))
        }
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
    }
    func testConsentNoDataAndMissingProviderUseLocalAdvice() async {
        let provider = Provider(.success(json))
        let snapshot = Fixture.assess([pulse])
        let denied = await AdvisorService.advice(for: snapshot, provider: provider, consent: Consent(granted: false))
        let absent = await AdvisorService.advice(for: snapshot, provider: nil, consent: Consent(granted: true))
        let empty = await AdvisorService.advice(for: Fixture.assess(), provider: provider, consent: Consent(granted: true))
        XCTAssertEqual(denied, LocalAdvisor.advice(for: snapshot))
        XCTAssertEqual(absent, denied)
        XCTAssertEqual(empty.headline, "数据不足")
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
    }
    func testTimeoutAndOfflineReturnLocalAdvice() async {
        let snapshot = Fixture.assess([pulse])
        for code: URLError.Code in [.timedOut, .notConnectedToInternet] {
            let provider = Provider(.failure(URLError(code)))
            let result = await AdvisorService.advice(for: snapshot, provider: provider, consent: Consent(granted: true))
            XCTAssertEqual(result, LocalAdvisor.advice(for: snapshot))
        }
    }
    func testEvaluationDistinguishesProviderAndFallbackSources() async {
        let snapshot = Fixture.assess([pulse])
        let consent = Consent(granted: true)
        let valid = await AdvisorService.evaluate(snapshot, provider: Provider(.success(json)), consent: consent)
        let invalid = await AdvisorService.evaluate(snapshot, provider: Provider(.success("{}")), consent: consent)
        let failed = await AdvisorService.evaluate(snapshot, provider: Provider(.failure(URLError(.timedOut))), consent: consent)
        let withoutProvider = await AdvisorService.evaluate(snapshot, provider: nil, consent: consent)
        guard case .provider = valid.source, case .invalidResponse = invalid.source,
              case .requestFailed(let error) = failed.source, case .local = withoutProvider.source else {
            return XCTFail("Unexpected advice sources")
        }
        XCTAssertEqual((error as? URLError)?.code, .timedOut)
        XCTAssertEqual(invalid.advice, withoutProvider.advice)
        XCTAssertEqual(failed.advice, withoutProvider.advice)
    }

    func testEvaluationKeepsSafetyAlertLocal() async {
        let provider = Provider(.success(json))
        let snapshot = Fixture.assess([pulse], feeling: .unwell)
        let result = await AdvisorService.evaluate(snapshot, provider: provider, consent: Consent(granted: true))
        guard case .local = result.source else { return XCTFail("Safety advice must be local") }
        XCTAssertEqual(result.advice.cautionLevel, .safetyAlert)
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
    }
    func testMalformedMissingUnknownOrBlankFieldsFallBack() {
        let snapshot = Fixture.assess([pulse])
        let invalid = ["garbage", "{}", json.replacingOccurrences(of: "normal", with: "unknown"),
                       json.replacingOccurrences(of: "状态平稳", with: "  "),
                       json.replacingOccurrences(of: "[\"量力而行。\"]", with: "[]")]
        for response in invalid {
            XCTAssertEqual(AdvisorService.resolve(response, for: snapshot), LocalAdvisor.advice(for: snapshot))
        }
    }
    func testFencedJSONAndOuterWhitespace() {
        let result = AdvisorService.resolve("  ```json\n" + json + "\n```  ", for: Fixture.assess([pulse]))
        XCTAssertEqual(result.headline, "状态平稳")
    }
    func testTiredFeelingAndLowScoreLocalAdvice() {
        XCTAssertEqual(LocalAdvisor.advice(for: Fixture.assess([pulse], feeling: .tired)).cautionLevel, .paceDown)
        XCTAssertEqual(LocalAdvisor.advice(for: Fixture.assess([Fixture.sample(.heartRate, 200)])).cautionLevel, .restNow)
        let night = LocalAdvisor.advice(for: Fixture.assess([Fixture.sample(.sleepMinutes, 450, night: true)]))
        XCTAssertTrue(night.dataConfidenceNote.contains("昨夜"))
    }
    func testOutboundSchemaOnlyContainsAllowlistedFieldsAndRelativeTime() throws {
        let check = try XCTUnwrap(QuickCheckSummary(at: Fixture.now.addingTimeInterval(-3700), meanBPM: 75,
                                                    peakBPM: 78, standardDeviationBPM: 1, changeBPM: -1))
        let summary = AdvisorSummary(Fixture.assess([pulse, Fixture.sample(.hrvRMSSD, 53, night: true),
                                                     Fixture.sample(.hrvSDNN, 13, night: true)],
                                                    feeling: .unwell, check: check))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        XCTAssertEqual(Set(obj.keys), ["context","feeling","subscores","score","evidence","quickCheck"])
        let evidence = try XCTUnwrap(obj["evidence"] as? [[String: Any]])
        let keys: Set<String> = ["metric","dimension","minutesAgo","freshness","deviation","isBuildingBaseline"]
        XCTAssertEqual(Set(evidence.flatMap(\.keys)), keys)
        XCTAssertTrue(evidence.contains { $0["metric"] as? String == "hrvRMSSD" })
        XCTAssertFalse(evidence.contains { $0["metric"] as? String == "hrvSDNN" && $0["dimension"] as? String == "nightVitals" })
        XCTAssertEqual(summary.quickCheck?.minutesAgo, 61)
        XCTAssertEqual(summary.quickCheck?.freshness, .stale)
        let payload = try XCTUnwrap(obj["quickCheck"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["meanBPM","peakBPM","changeBPM","standardDeviationBPM","freshness","minutesAgo"])
        let prompt = try AdvisorPrompt.build(summary)
        XCTAssertTrue(prompt.contains("safetyAlert"))
        XCTAssertTrue(prompt.contains("禁止建议继续高强度运动"))
        XCTAssertTrue(prompt.contains("\"feeling\":\"unwell\""))
    }
}
