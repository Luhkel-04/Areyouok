import Foundation

public struct MetricsAnalysisResult: Codable, Equatable, Sendable {
    public let overview: String
    public let strengths: String
    public let signalsToWatch: String
    public let completenessNote: String
}

public enum MetricsAnalysisPrompt {
    public static func build(_ summary: AdvisorSummary, language: AppLanguage = .zhHans) throws -> String {
        let data = try JSONEncoder().encode(summary.withoutUserContext())
        if language == .en {
            return """
            Use natural, gentle, plain English without algorithm or statistical terms. Discuss sleep, overnight signals, daytime energy and recovery from recent activity using only available readings. Keep the score. Be explicit about old or missing data. Do not diagnose or recommend strenuous exercise.
            Return JSON with four nonempty strings: overview, strengths, signalsToWatch and completenessNote.
            \(String(decoding: data, as: UTF8.self))
            """
        }
        return """
        根据已有记录，用家常话说说昨晚睡得怎样、白天是否容易累，以及最近运动后缓过来多少。保留本地分数。
        subscores 以 75 为稳态，effectiveWeights 是实际权重。偏离程度、采样距今多久和个人历史长短只供内部判断。
        workoutLoad.relativeRatio 大于 1 表示残余负荷超出参考。nightGateActive 只是评分规则，不能诊断疾病。
        只讨论有依据的维度；缺项、旧读数、低置信度或缺少可确认的优势时如实说明。勿建议高强度运动。
        \(SafetyGuardrail.disclaimer)
        只返回 JSON 对象，四项均为非空字符串：
        {"overview":"一句话说现在大概怎么样","strengths":"哪些地方看起来不错，为什么","signalsToWatch":"接下来可以留意什么","completenessNote":"哪些有最近的记录，哪些还说不准"}
        \(String(decoding: data, as: UTF8.self))
        """
    }
}

public protocol MetricsAnalysisProvider: Sendable {
    func metricsResponse(for summary: AdvisorSummary, language: AppLanguage) async throws -> String
}

public enum MetricsAnalysisError: LocalizedError, Equatable {
    case safetyAlert, missingScore, consentRequired, invalidResponse

    public var errorDescription: String? { message(in: .zhHans) }

    public func message(in language: AppLanguage) -> String? {
        switch self {
        case .safetyAlert: SafetyGuardrail.alert(for: .unwell, language: language)?.headline
        case .missingScore: language.text("目前没有足够数据来分析。")
        case .consentRequired: language.text("请在「设置」中开启「允许发送健康摘要」。")
        case .invalidResponse: language.text("DeepSeek 返回的分析格式有误，请重试。")
        }
    }
}

public enum MetricsAnalysisService {
    public static func evaluate(_ snapshot: VitalitySnapshot, provider: any MetricsAnalysisProvider,
                                consent: any HealthDataPrivacyConsentManager, language: AppLanguage = .zhHans) async throws -> MetricsAnalysisResult {
        try validate(snapshot)
        guard await consent.allowsSendingHealthSummary() else { throw MetricsAnalysisError.consentRequired }
        try Task.checkCancellation()
        let reply = try await provider.metricsResponse(for: AdvisorSummary(snapshot).withoutUserContext(), language: language)
        try Task.checkCancellation()
        return try resolve(reply, for: snapshot, language: language)
    }

    public static func resolve(_ reply: String, for snapshot: VitalitySnapshot, language: AppLanguage = .zhHans) throws -> MetricsAnalysisResult {
        try validate(snapshot)
        guard let result = try? JSONDecoder().decode(MetricsAnalysisResult.self, from: advisorJSONData(reply)) else {
            throw MetricsAnalysisError.invalidResponse
        }
        let overview = result.overview.trimmingCharacters(in: .whitespacesAndNewlines)
        let strengths = result.strengths.trimmingCharacters(in: .whitespacesAndNewlines)
        let signals = result.signalsToWatch.trimmingCharacters(in: .whitespacesAndNewlines)
        let completeness = result.completenessNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard language.accepts(prose: [overview, strengths, signals, completeness]), !overview.isEmpty, !strengths.isEmpty, !signals.isEmpty, !completeness.isEmpty else {
            throw MetricsAnalysisError.invalidResponse
        }
        return .init(overview: overview, strengths: strengths, signalsToWatch: signals, completenessNote: completeness)
    }

    private static func validate(_ snapshot: VitalitySnapshot) throws {
        guard SafetyGuardrail.alert(for: snapshot.feeling) == nil else { throw MetricsAnalysisError.safetyAlert }
        guard snapshot.score != nil else { throw MetricsAnalysisError.missingScore }
    }
}
