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
        score = snapshot.score
        level = snapshot.level
        safetyAlert = SafetyGuardrail.alert(for: snapshot.feeling) != nil
        shortAdvice = LocalAdvisor.advice(for: snapshot).headline
        let active = snapshot.evidence.filter { $0.influence > 0 && snapshot.effectiveWeights[$0.dimension, default: 0] > 0 }
        sampledAt = active.compactMap(\.sampledAt).max()
        updatedAt = snapshot.assessedAt
        let midnight = calendar.dateInterval(of: .day, for: updatedAt)?.end ?? updatedAt.addingTimeInterval(86400)
        let daytimeExpiry = active.filter { $0.dimension == .daytime }.compactMap(\.sampledAt)
            .map { $0.addingTimeInterval(4 * 3600) }.min()
        expiresAt = min(updatedAt.addingTimeInterval(3600), midnight, daytimeExpiry ?? midnight)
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
