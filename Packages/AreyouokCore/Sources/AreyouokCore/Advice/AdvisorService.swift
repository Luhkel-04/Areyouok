import Foundation

public protocol VitalityAdvisorProvider {
    /// Implementations set a request timeout and throw on transport, authentication or HTTP failure.
    func response(for summary: AdvisorSummary, language: AppLanguage) async throws -> String
}

public protocol HealthDataPrivacyConsentManager {
    func allowsSendingHealthSummary() async -> Bool
}

public struct AdvisorEvaluation: Sendable {
    public enum Source: Sendable {
        case local
        case provider
        case invalidResponse
        case requestFailed(any Error)
    }

    public let advice: VitalityAdvice
    public let source: Source
}

public enum AdvisorService {
    public static func advice(for snapshot: VitalitySnapshot, provider: (any VitalityAdvisorProvider)?,
                              consent: any HealthDataPrivacyConsentManager, userNote: String? = nil,
                              recentChecks: [RecentCheckSummary]? = nil, customContext: String? = nil,
                              allowsSendingUserInput: Bool = false, language: AppLanguage = .zhHans) async -> VitalityAdvice {
        await evaluate(snapshot, provider: provider, consent: consent, userNote: userNote, recentChecks: recentChecks,
                       customContext: customContext, allowsSendingUserInput: allowsSendingUserInput, language: language).advice
    }

    public static func evaluate(_ snapshot: VitalitySnapshot, provider: (any VitalityAdvisorProvider)?,
                                consent: any HealthDataPrivacyConsentManager, userNote: String? = nil,
                                recentChecks: [RecentCheckSummary]? = nil, customContext: String? = nil,
                                allowsSendingUserInput: Bool = false, language: AppLanguage = .zhHans) async -> AdvisorEvaluation {
        let local = LocalAdvisor.advice(for: snapshot, language: language)
        guard local.cautionLevel != .safetyAlert, snapshot.score != nil, let provider,
              await consent.allowsSendingHealthSummary(), !Task.isCancelled else {
            return .init(advice: local, source: .local)
        }
        do {
            let summary = AdvisorSummary(snapshot, userNote: allowsSendingUserInput ? userNote : nil,
                                         recentChecks: recentChecks,
                                         customContext: allowsSendingUserInput ? customContext : nil, language: language)
            let response = try await provider.response(for: summary, language: language)
            guard !Task.isCancelled else { return .init(advice: local, source: .local) }
            if var advice = decodedAdvice(response, for: snapshot, language: language) {
                if summary.userNote == nil { advice.extractedTags = nil }
                return .init(advice: advice, source: .provider)
            }
            return .init(advice: local, source: .invalidResponse)
        } catch {
            return .init(advice: local, source: .requestFailed(error))
        }
    }

    /// Use the current assessment when applying a cached or delayed response.
    public static func resolve(_ response: String, for snapshot: VitalitySnapshot, language: AppLanguage = .zhHans) -> VitalityAdvice {
        if let alert = SafetyGuardrail.alert(for: snapshot.feeling, language: language) { return alert }
        guard snapshot.score != nil, let advice = decodedAdvice(response, for: snapshot, language: language) else {
            return LocalAdvisor.advice(for: snapshot, language: language)
        }
        return advice
    }

    private static func decodedAdvice(_ response: String, for snapshot: VitalitySnapshot, language: AppLanguage = .zhHans) -> VitalityAdvice? {
        let data = advisorJSONData(response)
        if snapshot.feeling == .unreported {
            struct Focus: Decodable { let focus: Dimension }
            guard let focus = try? JSONDecoder().decode(Focus.self, from: data).focus,
                  snapshot.presentationValue(for: focus) != nil else { return nil }
            return LocalAdvisor.sensorSummary(snapshot, focus: focus, language: language)
        }
        guard var advice = try? JSONDecoder().decode(VitalityAdvice.self, from: data),
              !advice.actionAdvice.isEmpty,
              ([advice.headline, advice.summary, advice.dataConfidenceNote] + advice.actionAdvice + advice.keyDrivers)
                .allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        guard language.accepts(prose: [advice.headline, advice.summary, advice.dataConfidenceNote] + advice.actionAdvice + (advice.mismatchInsight.map { [$0] } ?? [])),
              advice.keyDrivers.allSatisfy({ language.accepts(prose: [$0]) || ["HRV", "RMSSD", "SDNN"].contains($0) }) else { return nil }
        if let tags = advice.extractedTags { advice.extractedTags = SelfCheckNote.displayTags(tags, in: language) }
        if !AdvisorSummary.hasScoreFeelingMismatch(score: snapshot.score, feeling: snapshot.feeling) {
            advice.mismatchInsight = nil
        }
        return advice
    }
}

func advisorJSONData(_ response: String) -> Data {
    let json = response.trimmingCharacters(in: .whitespacesAndNewlines)
    if json.hasPrefix("```"), json.hasSuffix("```"), let newline = json.firstIndex(where: \.isNewline) {
        return Data(json[json.index(after: newline)...].dropLast(3).utf8)
    }
    return Data(json.utf8)
}
