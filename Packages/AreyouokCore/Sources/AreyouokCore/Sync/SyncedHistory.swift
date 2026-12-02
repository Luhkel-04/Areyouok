import Foundation

public struct SyncedDailyScore: Codable, Equatable, Sendable, Identifiable {
    public let date: Date
    public let score: Int
    public var id: Date { date }

    public init?(date: Date, score: Int) {
        guard (0...100).contains(score) else { return nil }
        self.date = date
        self.score = score
    }
}

public struct SyncedCheckRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public let context: ActivityContext
    public let feeling: Feeling
    public let score: Int?
    public let tags: [String]

    public init(id: UUID, date: Date, context: ActivityContext, feeling: Feeling, score: Int?, tags: [String] = []) {
        self.id = id
        self.date = date
        self.context = context
        self.feeling = feeling
        self.score = score.flatMap { (0...100).contains($0) ? $0 : nil }
        self.tags = SelfCheckNote.shareableTags(tags)
    }

    public init(_ record: SelfCheckRecord) {
        self.init(id: record.id, date: record.date, context: record.context, feeling: record.feeling,
                  score: record.score, tags: record.tags ?? [])
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: fields.decode(UUID.self, forKey: .id), date: fields.decode(Date.self, forKey: .date),
                      context: fields.decode(ActivityContext.self, forKey: .context),
                      feeling: fields.decode(Feeling.self, forKey: .feeling),
                      score: fields.decodeIfPresent(Int.self, forKey: .score),
                      tags: fields.decodeIfPresent([String].self, forKey: .tags) ?? [])
    }
}

public struct SyncedTrendReview: Codable, Equatable, Sendable {
    public let headline: String
    public let weeklyAdvice: String

    public init(_ insight: TrendInsight) {
        headline = syncText(insight.headline, bytes: 300)
        weeklyAdvice = syncText(insight.weeklyAdvice, bytes: 700)
    }
}

public struct SyncedHistory: Codable, Equatable, Sendable {
    public var daily: [SyncedDailyScore]
    public var checks: [SyncedCheckRecord]
    public var review: SyncedTrendReview?

    public init(daily: [SyncedDailyScore] = [], checks: [SyncedCheckRecord] = [], review: SyncedTrendReview? = nil) {
        self.daily = daily
        self.checks = checks
        self.review = review
    }

    public func merging(local: Self, at now: Date, calendar: Calendar) -> Self {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        func latestByDay(_ rows: [SyncedDailyScore]) -> [Date: SyncedDailyScore] {
            var result: [Date: SyncedDailyScore] = [:]
            for row in rows where (start...now).contains(row.date) && (0...100).contains(row.score) {
                let day = calendar.startOfDay(for: row.date)
                if result[day].map({ $0.date >= row.date }) != true { result[day] = row }
            }
            return result
        }
        let days = latestByDay(local.daily).merging(latestByDay(daily)) { _, phone in phone }
        var rows: [UUID: SyncedCheckRecord] = [:]
        for row in local.checks { rows[row.id] = row }
        for row in checks {
            rows[row.id] = SyncedCheckRecord(id: row.id, date: row.date, context: row.context, feeling: row.feeling,
                                             score: rows[row.id]?.score ?? row.score, tags: row.tags)
        }
        return Self(daily: days.values.sorted { $0.date < $1.date },
                    checks: Array(rows.values.sorted {
                        SyncStamp(eventID: $0.id, timestamp: $0.date) > SyncStamp(eventID: $1.id, timestamp: $1.date)
                    }.prefix(14)), review: review)
    }

    mutating func trimForWire() -> Bool {
        if review != nil { review = nil }
        else if let oldest = checks.indices.min(by: { checks[$0].date < checks[$1].date }) {
            checks.remove(at: oldest)
        } else if let oldest = daily.indices.min(by: { daily[$0].date < daily[$1].date }) {
            daily.remove(at: oldest)
        }
        else { return false }
        return true
    }
}

func syncText(_ source: String, bytes: Int) -> String {
    var result = ""
    var count = 0
    let normalized = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    for character in normalized {
        count += String(character).utf8.count
        guard count <= bytes else { break }
        result.append(character)
    }
    return result
}
