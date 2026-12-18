import Foundation

public struct TrendDaySummary: Encodable, Sendable {
    public struct Check: Encodable, Sendable {
        public let context: ActivityContext
        public let feeling: Feeling
        public let tags: [String]

        public init(context: ActivityContext, feeling: Feeling, tags: [String], language: AppLanguage = .zhHans) {
            self.context = context
            self.feeling = feeling
            self.tags = SelfCheckNote.displayTags(tags, in: language)
        }
    }

    public let daysAgo: Int
    public let score: Int
    public let morningBase: Double?
    public let intradayDelta: Double?
    public let nightGateActive: Bool?
    public let sleepScore: Double?
    public let nightVitalsScore: Double?
    public let daytimeScore: Double?
    public let scoringModel: VitalityScoringModel?
    public let checks: [Check]

    public init(daysAgo: Int, score: Int, morningBase: Double? = nil, intradayDelta: Double? = nil,
                nightGateActive: Bool? = nil, sleepScore: Double? = nil, nightVitalsScore: Double? = nil,
                daytimeScore: Double? = nil, scoringModel: VitalityScoringModel? = nil, checks: [Check] = []) {
        self.daysAgo = daysAgo
        self.score = score
        self.morningBase = morningBase
        self.intradayDelta = intradayDelta
        self.nightGateActive = nightGateActive
        self.sleepScore = sleepScore
        self.nightVitalsScore = nightVitalsScore
        self.daytimeScore = daytimeScore
        self.scoringModel = scoringModel
        self.checks = checks
    }
}

public struct TrendSummary: Encodable, Sendable {
    public static let minimumDays = 3

    public let windowDays: Int
    public let days: [TrendDaySummary]

    public init(windowDays: Int, days: [TrendDaySummary]) {
        self.windowDays = windowDays
        var seen = Set<Int>()
        self.days = days.filter {
            $0.daysAgo >= 0 && $0.daysAgo < windowDays && (0...100).contains($0.score)
                && seen.insert($0.daysAgo).inserted
        }.sorted { $0.daysAgo > $1.daysAgo }
    }

    fileprivate func validate() throws {
        guard windowDays == 7 || windowDays == 14 else { throw TrendError.unsupportedWindow }
        guard days.count >= Self.minimumDays else { throw TrendError.insufficientDays }
    }
}

public struct TrendInsight: Codable, Equatable, Sendable {
    public let headline: String
    public let patternSummary: String
    public let weeklyAdvice: String
    public let confidenceNote: String
}

public enum TrendPrompt {
    public static func build(_ summary: TrendSummary, language: AppLanguage = .zhHans) throws -> String {
        try summary.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(summary), as: UTF8.self)
        if language == .en {
            return """
            Review these records in natural, gentle, plain English without algorithm or statistical terms. daysAgo is relative to today. Missing days are unknown. Separate one-off changes from repeated patterns. Do not treat legacy intradayDelta as daytimeScore or differences between score versions as health changes. Check-ins are subjective clues.
            This is a retrospective. Do not diagnose or recommend strenuous activity, especially after a report of feeling unwell. Return JSON with four nonempty strings: headline, patternSummary, weeklyAdvice and confidenceNote. Describe the coverage honestly and suggest one small next step.
            \(json)
            """
        }
        return """
        用简短中文回顾这段时间的活力记录。daysAgo 为相对天数，0 表示今天。缺少的日期和字段都表示没有记录，不能用零补齐，也不能把间隔的记录当成连续天数。
        区分单日波动与连续多日的变化。aPlus 模型的 sleepScore、nightVitalsScore 和 daytimeScore 均为 0–100 分，75 分是稳态。旧记录可能含 morningBase 和有符号的 intradayDelta，不能把 intradayDelta 当作 daytimeScore，也不能把跨评分版本的变化直接当作身体状态变化。nightGateActive 只代表评分规则。自查是主观线索，避免断言因果。
        这是历史复盘，不判断此刻是否适合运动或继续活动。记录出现明显不适时，不得建议硬撑或继续高强度活动。禁止作出医疗诊断。
        \(SafetyGuardrail.disclaimer)
        只返回一个 JSON 对象，四个字段均为非空字符串：
        {"headline":"一句话说说这几天过得怎么样","patternSummary":"两三句说清哪些情况只出现一次，哪些反复出现","weeklyAdvice":"接下来几天可以试的一件小事","confidenceNote":"有几天记录，哪些还看不准"}
        \(json)
        """
    }
}

public protocol TrendAdvisorProvider: Sendable {
    func response(for summary: TrendSummary, language: AppLanguage) async throws -> String
}

public enum TrendError: LocalizedError, Equatable {
    case unsupportedWindow, insufficientDays, consentRequired, invalidResponse

    public var errorDescription: String? { message(in: .zhHans) }

    public func message(in language: AppLanguage) -> String? {
        switch self {
        case .unsupportedWindow: language.text("请选择 7 天或 14 天。")
        case .insufficientDays: language.text("累计满 3 天记录后，可生成跨天状态复盘。")
        case .consentRequired: language.text("请在「设置」中开启「允许发送健康摘要」。")
        case .invalidResponse: language.text("DeepSeek 返回的复盘格式有误，请重试。")
        }
    }
}

public enum TrendService {
    public static func evaluate(_ summary: TrendSummary, provider: any TrendAdvisorProvider,
                                consent: any HealthDataPrivacyConsentManager, language: AppLanguage = .zhHans) async throws -> TrendInsight {
        try summary.validate()
        guard await consent.allowsSendingHealthSummary() else { throw TrendError.consentRequired }
        try Task.checkCancellation()
        let response = try await provider.response(for: summary, language: language)
        try Task.checkCancellation()
        return try resolve(response, language: language)
    }

    public static func resolve(_ response: String, language: AppLanguage = .zhHans) throws -> TrendInsight {
        guard let insight = try? JSONDecoder().decode(TrendInsight.self, from: advisorJSONData(response)) else {
            throw TrendError.invalidResponse
        }
        let headline = insight.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = insight.patternSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let advice = insight.weeklyAdvice.trimmingCharacters(in: .whitespacesAndNewlines)
        let confidence = insight.confidenceNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard language.accepts(prose: [headline, pattern, advice, confidence]), !headline.isEmpty, !pattern.isEmpty, !advice.isEmpty, !confidence.isEmpty else {
            throw TrendError.invalidResponse
        }
        return TrendInsight(headline: headline, patternSummary: pattern, weeklyAdvice: advice, confidenceNote: confidence)
    }
}
