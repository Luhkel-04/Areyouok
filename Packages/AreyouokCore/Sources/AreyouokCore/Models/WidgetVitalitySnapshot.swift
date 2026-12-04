import Foundation

public struct WidgetVitalitySnapshot: Codable, Equatable, Sendable {
    public let score: Int?
    public let level: VitalityLevel?
    public let safetyAlert: Bool
    public let shortAdvice: String
    public let sampledAt: Date?
    public let updatedAt: Date
    public let expiresAt: Date

    public init(_ snapshot: VitalitySnapshot, calendar: Calendar = .current) {
        let active = snapshot.contributingEvidence
        let oldestDaytime = active.filter { $0.dimension == .daytime }.compactMap(\.sampledAt).min()
        let latest = (active.compactMap(\.sampledAt) + [snapshot.workoutEvidenceAt].compactMap { $0 }).max()
        self.init(snapshot, sampledAt: latest,
                  daytimeSampleAt: oldestDaytime, calendar: calendar)
    }

    public init(_ assessment: SyncedAssessment, calendar: Calendar = .current, validUntil: Date? = nil) {
        self.init(assessment.snapshot, sampledAt: assessment.latestSampleAt ?? assessment.latestDaytimeSampleAt,
                  daytimeSampleAt: assessment.oldestDaytimeSampleAt ?? assessment.latestDaytimeSampleAt, calendar: calendar,
                  validUntil: validUntil)
    }

    private init(_ snapshot: VitalitySnapshot, sampledAt: Date?, daytimeSampleAt: Date?, calendar: Calendar,
                 validUntil: Date? = nil) {
        score = snapshot.score
        level = snapshot.level
        safetyAlert = SafetyGuardrail.alert(for: snapshot.feeling) != nil
        shortAdvice = LocalAdvisor.advice(for: snapshot).headline
        self.sampledAt = sampledAt
        updatedAt = snapshot.assessedAt
        let midnight = calendar.dateInterval(of: .day, for: updatedAt)?.end ?? updatedAt.addingTimeInterval(86400)
        let daytimeExpiry = daytimeSampleAt?.addingTimeInterval(4 * 3600)
        let workoutExpiry = snapshot.workoutEvidenceAt?.addingTimeInterval(WorkoutLoadEngine.residualWindow)
        expiresAt = min(updatedAt.addingTimeInterval(3600), midnight, daytimeExpiry ?? midnight,
                        workoutExpiry ?? midnight, validUntil ?? midnight)
    }

    public enum Display: Equatable { case alert, missing, stale, current }
    public func display(at date: Date) -> Display {
        if safetyAlert { return .alert }
        guard let score, (0...100).contains(score), sampledAt != nil else { return .missing }
        return date >= expiresAt ? .stale : .current
    }
}

public extension VitalityLevel {
    var statusWord: String {
        switch self {
        case .peak: "活力充沛"
        case .good: "状态良好"
        case .moderate: "精力一般"
        case .rest: "需要休息"
        }
    }
}
