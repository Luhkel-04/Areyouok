import Foundation

public protocol VitalityAdvisorProvider {
    /// Implementations set a request timeout and throw on transport, authentication or HTTP failure.
    func response(for summary: AdvisorSummary) async throws -> String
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
                              consent: any HealthDataPrivacyConsentManager) async -> VitalityAdvice {
        await evaluate(snapshot, provider: provider, consent: consent).advice
    }

    public static func evaluate(_ snapshot: VitalitySnapshot, provider: (any VitalityAdvisorProvider)?,
                                consent: any HealthDataPrivacyConsentManager) async -> AdvisorEvaluation {
        let local = LocalAdvisor.advice(for: snapshot)
        guard local.cautionLevel != .safetyAlert, snapshot.score != nil, let provider,
              await consent.allowsSendingHealthSummary(), !Task.isCancelled else {
            return .init(advice: local, source: .local)
        }
        do {
            let response = try await provider.response(for: AdvisorSummary(snapshot))
            if let advice = decode(response) {
                return .init(advice: advice, source: .provider)
            }
            return .init(advice: local, source: .invalidResponse)
        } catch {
            return .init(advice: local, source: .requestFailed(error))
        }
    }

    /// Use the current assessment when applying a cached or delayed response.
    public static func resolve(_ response: String, for snapshot: VitalitySnapshot) -> VitalityAdvice {
        if let alert = SafetyGuardrail.alert(for: snapshot.feeling) { return alert }
        guard snapshot.score != nil, let advice = decode(response) else {
            return LocalAdvisor.advice(for: snapshot)
        }
        return advice
    }

    private static func decode(_ response: String) -> VitalityAdvice? {
        var json = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let newline = json.firstIndex(of: "\n") {
            let body = json[json.index(after: newline)...]
            json = String(body.dropLast(3))
        }
        guard let advice = try? JSONDecoder().decode(VitalityAdvice.self, from: Data(json.utf8)),
              !advice.actionAdvice.isEmpty,
              ([advice.headline, advice.summary, advice.dataConfidenceNote] + advice.actionAdvice + advice.keyDrivers)
                .allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        return advice
    }
}
