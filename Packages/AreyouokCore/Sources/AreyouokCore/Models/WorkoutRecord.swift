import Foundation

public enum WorkoutCategory: String, Codable, Sendable {
    case cardio, strength, hiit, mixed, recovery
}

public struct WorkoutRecord: Sendable {
    public let interval: DateInterval
    public let category: WorkoutCategory
    public let averageHeartRate: Double?
    public let activeEnergyKcal: Double?
    public let effortScore: Double?
    /// Elapsed training time in seconds, excluding pauses when the source provides it.
    public let activeDuration: TimeInterval

    public init?(interval: DateInterval, category: WorkoutCategory, averageHeartRate: Double? = nil,
                 activeEnergyKcal: Double? = nil, effortScore: Double? = nil, activeDuration: TimeInterval? = nil) {
        let activeDuration = activeDuration ?? interval.duration
        guard interval.start.timeIntervalSinceReferenceDate.isFinite,
              interval.end.timeIntervalSinceReferenceDate.isFinite,
              interval.duration > 0, interval.duration <= 24 * 3600,
              activeDuration > 0, activeDuration <= interval.duration else { return nil }
        self.interval = interval
        self.category = category
        self.activeDuration = activeDuration
        self.averageHeartRate = averageHeartRate.flatMap { Metric.heartRate.accepts($0) ? $0 : nil }
        self.activeEnergyKcal = activeEnergyKcal.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.effortScore = effortScore.flatMap { (1...10).contains($0) ? $0 : nil }
    }
}

public struct ActivityBucket: Sendable {
    public let interval: DateInterval
    public let activeEnergyKcal: Double
    public let exerciseMinutes: Double
    public let averageHeartRate: Double?

    public init?(interval: DateInterval, activeEnergyKcal: Double, exerciseMinutes: Double,
                 averageHeartRate: Double? = nil) {
        guard interval.start.timeIntervalSinceReferenceDate.isFinite,
              interval.end.timeIntervalSinceReferenceDate.isFinite,
              interval.duration > 0, interval.duration <= 3600,
              activeEnergyKcal.isFinite, activeEnergyKcal >= 0,
              (0...(interval.duration / 60)).contains(exerciseMinutes) else { return nil }
        self.interval = interval
        self.activeEnergyKcal = activeEnergyKcal
        self.exerciseMinutes = exerciseMinutes
        self.averageHeartRate = averageHeartRate.flatMap { Metric.heartRate.accepts($0) ? $0 : nil }
    }
}

public enum WorkoutLoadLevel: String, Codable, Sendable {
    case none, light, moderate, high, excessive

    init(ratio: Double) {
        switch ratio {
        case 2.25...: self = .excessive
        case 1.4...: self = .high
        case 0.6...: self = .moderate
        case let ratio where ratio > 0: self = .light
        default: self = .none
        }
    }
}

public struct WorkoutLoadSnapshot: Codable, Equatable, Sendable {
    public let todayLoad: Double
    public let residualLoad: Double
    public let baselineLoad: Double
    public let relativeRatio: Double
    public let level: WorkoutLoadLevel
    public var todayLevel: WorkoutLoadLevel { .init(ratio: todayLoad / baselineLoad) }
    public internal(set) var daytimePenalty: Double
    public let latestWorkoutEndedAt: Date?
    public let latestWorkoutCategory: WorkoutCategory?
    public let todayWorkoutCount: Int
    public let isBuildingBaseline: Bool
    public let latestImplicitActivityEndedAt: Date?
    public let hasImplicitActivityToday: Bool?

    public var latestActivityEndedAt: Date? {
        guard let implicit = latestImplicitActivityEndedAt else { return latestWorkoutEndedAt }
        return max(latestWorkoutEndedAt ?? implicit, implicit)
    }

    public enum Source: String, Codable, Sendable { case explicit, activityRings }

    public var latestActivitySource: Source? {
        if let implicit = latestImplicitActivityEndedAt, implicit > (latestWorkoutEndedAt ?? .distantPast) {
            return .activityRings
        }
        return latestWorkoutEndedAt != nil ? .explicit : nil
    }

    var isValid: Bool {
        todayLoad.isFinite && todayLoad >= 0 && residualLoad.isFinite && residualLoad >= 0
            && baselineLoad.isFinite && baselineLoad > 0 && (todayLoad / baselineLoad).isFinite
            && relativeRatio.isFinite && relativeRatio >= 0 && level == WorkoutLoadLevel(ratio: relativeRatio)
            && (0...WorkoutLoadEngine.maximumPenalty).contains(daytimePenalty)
            && todayWorkoutCount >= 0 && (latestWorkoutEndedAt == nil) == (latestWorkoutCategory == nil)
            && (hasImplicitActivityToday != true || latestImplicitActivityEndedAt != nil)
    }
}
