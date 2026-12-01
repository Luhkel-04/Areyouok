import Foundation
import AreyouokCore

extension DailyAssessment {
    init?(snapshot: VitalitySnapshot, at date: Date) {
        guard let score = snapshot.score else { return nil }
        self.init(date: date, score: score, morningBase: snapshot.morningBase, intradayDelta: snapshot.intradayDelta,
                  nightGateActive: snapshot.nightGate.isActive, sleepScore: snapshot.subscores[.sleep],
                  nightVitalsScore: snapshot.subscores[.nightVitals])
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

    init(_ snapshot: VitalitySnapshot) {
        score = snapshot.score
        morningBase = snapshot.morningBase
        intradayDelta = snapshot.intradayDelta
        nightGateActive = snapshot.nightGate.isActive
        intradayPositiveCapped = snapshot.intradayPositiveCapped
        isLowConfidence = snapshot.isLowConfidence
        evidence = snapshot.evidence.compactMap {
            guard $0.influence > 0, let deviation = $0.deviation else { return nil }
            return .init(metric: $0.metric, dimension: $0.dimension, deviation: deviation)
        }
    }

    func hasChanged(from previous: Self) -> Bool {
        guard let score, let previousScore = previous.score else { return false }
        if abs(score - previousScore) >= 8 { return true }
        if changed(morningBase, previous.morningBase, by: 8) || changed(intradayDelta, previous.intradayDelta, by: 8) {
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
            && intradayPositiveCapped == previous.intradayPositiveCapped
            && isLowConfidence == previous.isLowConfidence
            && !changed(morningBase, previous.morningBase, by: 1)
            && !changed(intradayDelta, previous.intradayDelta, by: 1)
            && evidence.allSatisfy { current in
                previous.evidence.contains {
                    $0.metric == current.metric && $0.dimension == current.dimension
                        && abs($0.deviation - current.deviation) < 1
                }
            }
    }

    private func changed(_ lhs: Double?, _ rhs: Double?, by threshold: Double) -> Bool {
        guard let lhs, let rhs else { return false } // Legacy references use the total and deviations.
        return abs(lhs - rhs) >= threshold
    }
}

struct AssessmentHistory: Codable {
    var daily: [DailyAssessment] = []
    var checks: [SelfCheckRecord] = []
    var lastRequestAt: Date?
    var lastRequestReference: AdviceReference?
    var lastMorningAt: Date?
    var lastMorningSample: Date?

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
