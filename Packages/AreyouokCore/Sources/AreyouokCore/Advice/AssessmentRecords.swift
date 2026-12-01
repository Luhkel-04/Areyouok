import Foundation

public struct DailyAssessment: Codable, Identifiable, Sendable {
    public let date: Date
    public let score: Int
    public let morningBase: Double?
    public let intradayDelta: Double?
    public let nightGateActive: Bool?
    public let sleepScore: Double?
    public let nightVitalsScore: Double?
    public var id: Date { date }

    public init(date: Date, score: Int, morningBase: Double? = nil, intradayDelta: Double? = nil,
                nightGateActive: Bool? = nil, sleepScore: Double? = nil, nightVitalsScore: Double? = nil) {
        self.date = date
        self.score = score
        self.morningBase = morningBase
        self.intradayDelta = intradayDelta
        self.nightGateActive = nightGateActive
        self.sleepScore = sleepScore
        self.nightVitalsScore = nightVitalsScore
    }
}

public struct SelfCheckRecord: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let context: ActivityContext
    public let feeling: Feeling
    public var score: Int?
    public let note: String?
    public var tags: [String]?
    public var morningBase: Double?
    public var intradayDelta: Double?

    public init(id: UUID, date: Date, context: ActivityContext, feeling: Feeling, score: Int?,
                note: String? = nil, tags: [String]? = nil, morningBase: Double? = nil, intradayDelta: Double? = nil) {
        self.id = id
        self.date = date
        self.context = context
        self.feeling = feeling
        self.score = score
        self.note = note
        self.tags = tags
        self.morningBase = morningBase
        self.intradayDelta = intradayDelta
    }
}
