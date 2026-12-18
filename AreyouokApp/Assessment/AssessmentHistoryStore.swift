import Foundation
import AreyouokCore

extension DailyAssessment {
    init?(snapshot: VitalitySnapshot, at date: Date) {
        guard let score = snapshot.score else { return nil }
        self.init(date: date, score: score, nightGateActive: snapshot.nightGate.isActive,
                  sleepScore: snapshot.subscores[.sleep], nightVitalsScore: snapshot.subscores[.nightVitals],
                  daytimeScore: snapshot.subscores[.daytime], scoringModel: .adaptiveThreeDimension)
    }
}

struct AdviceReference: Codable {
    struct Evidence: Codable {
        let metric: Metric
        let dimension: AreyouokCore.Dimension
        let deviation: Double
    }

    let score: Int?
    let evidence: [Evidence]
    let morningBase: Double?
    let intradayDelta: Double?
    let nightGateActive: Bool?
    let intradayPositiveCapped: Bool?
    let isLowConfidence: Bool?
    let daytimeScore: Double?
    let daytimeWeight: Double?
    let scoringModel: VitalityScoringModel?

    init(_ snapshot: VitalitySnapshot) {
        score = snapshot.score
        morningBase = nil
        intradayDelta = nil
        nightGateActive = snapshot.nightGate.isActive
        intradayPositiveCapped = nil
        isLowConfidence = snapshot.isLowConfidence
        daytimeScore = snapshot.subscores[.daytime]
        daytimeWeight = snapshot.effectiveWeights[.daytime]
        scoringModel = .adaptiveThreeDimension
        evidence = snapshot.evidence.compactMap {
            guard $0.influence > 0, let deviation = $0.deviation else { return nil }
            return .init(metric: $0.metric, dimension: $0.dimension, deviation: deviation)
        }
    }

    func hasChanged(from previous: Self) -> Bool {
        guard let score, let previousScore = previous.score else { return false }
        if abs(score - previousScore) >= 8 { return true }
        if changed(daytimeScore ?? LocalVitalityEngine.steadyStateScore,
                   previous.daytimeScore ?? LocalVitalityEngine.steadyStateScore, by: 12)
            || changed(daytimeWeight ?? 0, previous.daytimeWeight ?? 0, by: 0.10) {
            return true
        }
        if let old = previous.nightGateActive, nightGateActive != old { return true }
        return evidence.contains { current in
            previous.evidence.contains {
                $0.metric == current.metric && $0.dimension == current.dimension
                    && abs($0.deviation - current.deviation) >= 1
            }
        }
    }

    func matchesAdvice(_ previous: Self) -> Bool {
        score != nil && score == previous.score && evidence.count == previous.evidence.count
            && nightGateActive == previous.nightGateActive
            && isLowConfidence == previous.isLowConfidence
            && (daytimeScore == nil) == (previous.daytimeScore == nil)
            && !changed(daytimeScore ?? 0, previous.daytimeScore ?? 0, by: 1)
            && !changed(daytimeWeight ?? 0, previous.daytimeWeight ?? 0, by: 0.01)
            && evidence.allSatisfy { current in
                previous.evidence.contains {
                    $0.metric == current.metric && $0.dimension == current.dimension
                        && abs($0.deviation - current.deviation) < 1
                }
            }
    }

    private func changed(_ lhs: Double, _ rhs: Double, by threshold: Double) -> Bool {
        abs(lhs - rhs) + 1e-9 >= threshold
    }
}

struct CachedTrendReview: Codable {
    let windowDays: Int
    let generatedAt: Date
    let latestDailyDate: Date
    let insight: TrendInsight
    var language: AppLanguage?
}

struct TrendReviewWindow {
    let domain: ClosedRange<Date>
    let records: [DailyAssessment]
    private let days: Int
    private let now: Date
    private let calendar: Calendar

    init(days: Int, records: [DailyAssessment], at now: Date, calendar: Calendar) {
        self.days = days
        self.now = now
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        domain = start...end
        var seen = Set<Date>()
        self.records = records.sorted { $0.date > $1.date }.filter {
            $0.date >= start && $0.date <= now && (0...100).contains($0.score)
                && seen.insert(calendar.startOfDay(for: $0.date)).inserted
        }.reversed()
    }

    func summary(checks: [SelfCheckRecord], language: AppLanguage) -> TrendSummary {
        let groupedChecks = Dictionary(grouping: checks.filter { $0.date <= now && domain.contains($0.date) }) {
            calendar.startOfDay(for: $0.date)
        }
        let today = calendar.startOfDay(for: now)
        let daySummaries = records.compactMap { record -> TrendDaySummary? in
            let day = calendar.startOfDay(for: record.date)
            guard let daysAgo = calendar.dateComponents([.day], from: day, to: today).day else { return nil }
            let checks = groupedChecks[day, default: []].map {
                TrendDaySummary.Check(context: $0.context, feeling: $0.feeling, tags: $0.tags ?? [], language: language)
            }
            return TrendDaySummary(daysAgo: daysAgo, score: record.score, morningBase: record.morningBase,
                                   intradayDelta: record.intradayDelta, nightGateActive: record.nightGateActive,
                                   sleepScore: record.sleepScore, nightVitalsScore: record.nightVitalsScore,
                                   daytimeScore: record.daytimeScore, scoringModel: record.scoringModel,
                                   checks: checks)
        }
        return TrendSummary(windowDays: days, days: daySummaries)
    }
}

struct AssessmentHistory: Codable {
    var daily: [DailyAssessment] = []
    var checks: [SelfCheckRecord] = []
    var lastRequestAt: Date?
    var lastRequestReference: AdviceReference?
    var lastMorningAt: Date?
    var lastMorningSample: Date?
    var aiInbox: [AIInboxRecord]?
    var trendReviews: [Int: CachedTrendReview]?
    var currentCheck: SyncedSelfCheck?
    var latestQuickCheck: QuickCheckSummary?
    var quickCheckStamp: SyncStamp?
    var quickCheckOriginalSampledAt: Date?
    var pendingWatchCheckID: UUID?
    var syncedPreferences: SyncedPreferences?

    mutating func recordDaily(_ record: DailyAssessment, calendar: Calendar) {
        let sameDay = { (existing: DailyAssessment) in calendar.isDate(existing.date, inSameDayAs: record.date) }
        let later = daily.filter { sameDay($0) && $0.date > record.date }.max { $0.date < $1.date }
        daily.removeAll(where: sameDay)
        daily.append(later ?? record)
    }

    mutating func trim(at now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        if let limit = calendar.date(byAdding: .day, value: -13, to: today) {
            daily.removeAll { $0.date < limit }
        }
        if let limit = calendar.date(byAdding: .day, value: -89, to: today) {
            checks.removeAll { $0.date < limit }
        }
    }
}

struct AssessmentHistoryStore {
    private let directory = URL.applicationSupportDirectory.appending(path: "Areyouok", directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "assessment-history.json") }

    func load() throws -> AssessmentHistory {
        do {
            return try JSONDecoder().decode(AssessmentHistory.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return AssessmentHistory()
        }
    }

    func save(_ history: AssessmentHistory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var localDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try localDirectory.setResourceValues(values)
        try JSONEncoder().encode(history).write(to: file, options: [.atomic, .completeFileProtection])
    }
}
