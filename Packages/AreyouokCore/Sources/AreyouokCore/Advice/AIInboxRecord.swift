import Foundation

public struct AIInboxRecord: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case interpretation, decision, metricsAnalysis, improvementPlan
    }

    public enum Payload: Codable, Equatable, Sendable {
        case interpretation(advice: VitalityAdvice)
        case decision(question: String, advice: DecisionAdvice)
        case metricsAnalysis(result: MetricsAnalysisResult)
        case improvementPlan(plan: ImprovementPlan, windowDays: Int?)

        public var kind: Kind {
            switch self {
            case .interpretation: .interpretation
            case .decision: .decision
            case .metricsAnalysis: .metricsAnalysis
            case .improvementPlan: .improvementPlan
            }
        }

        func title(in language: AppLanguage) -> String {
            switch self {
            case .interpretation(let advice): advice.headline
            case .decision(let question, _): question
            case .metricsAnalysis: language.text("三维数据分析")
            case .improvementPlan(let plan, _): plan.headline
            }
        }
    }

    public let language: AppLanguage?
    public let id: UUID
    public let createdAt: Date
    public let kind: Kind
    public let title: String
    public let scoreAtCreation: Int?
    public var isStarred: Bool
    public let payload: Payload

    public init(id: UUID = UUID(), createdAt: Date = Date(), scoreAtCreation: Int?, payload: Payload, language: AppLanguage = .zhHans) {
        self.language = language
        self.id = id
        self.createdAt = createdAt
        self.kind = payload.kind
        self.title = payload.title(in: language)
        self.scoreAtCreation = scoreAtCreation
        self.isStarred = false
        self.payload = payload
    }
}
