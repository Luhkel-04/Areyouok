import Foundation
import AreyouokCore

struct DailyAssessment: Codable, Identifiable {
    let date: Date
    let score: Int
    var id: Date { date }
}

struct SelfCheckRecord: Codable, Identifiable {
    let id: UUID
    let date: Date
    let context: ActivityContext
    let feeling: Feeling
    let score: Int?
}

struct AdviceReference: Codable {
    struct Evidence: Codable {
        let metric: Metric
        let dimension: AreyouokCore.Dimension
        let deviation: Double
    }

    let score: Int?
    let evidence: [Evidence]

    init(_ snapshot: VitalitySnapshot) {
        score = snapshot.score
        evidence = snapshot.evidence.compactMap {
            guard $0.influence > 0, let deviation = $0.deviation else { return nil }
            return .init(metric: $0.metric, dimension: $0.dimension, deviation: deviation)
        }
    }

    func hasChanged(from previous: Self) -> Bool {
        guard let score, let previousScore = previous.score else { return false }
        if abs(score - previousScore) >= 8 { return true }
        return evidence.contains { current in
            previous.evidence.contains {
                $0.metric == current.metric && $0.dimension == current.dimension
                    && abs($0.deviation - current.deviation) >= 1
            }
        }
    }

    func matchesAdvice(_ previous: Self) -> Bool {
        score != nil && score == previous.score && evidence.count == previous.evidence.count
            && evidence.allSatisfy { current in
                previous.evidence.contains {
                    $0.metric == current.metric && $0.dimension == current.dimension
                        && abs($0.deviation - current.deviation) < 1
                }
            }
    }
}

struct AssessmentHistory: Codable {
    var daily: [DailyAssessment] = []
    var checks: [SelfCheckRecord] = []
    var lastRequestAt: Date?
    var lastRequestReference: AdviceReference?
    var lastMorningAt: Date?
    var lastMorningSample: Date?

    mutating func recordDaily(score: Int, at now: Date, calendar: Calendar) {
        daily.removeAll { calendar.isDate($0.date, inSameDayAs: now) }
        daily.append(.init(date: now, score: score))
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
