import Foundation

public struct SyncStamp: Codable, Equatable, Comparable, Sendable {
    public let eventID: UUID
    public let timestamp: Date

    public init(eventID: UUID = UUID(), timestamp: Date = Date()) {
        self.eventID = eventID
        self.timestamp = timestamp
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
        return lhs.eventID.uuidString < rhs.eventID.uuidString
    }
}

public struct SyncedSelfCheck: Codable, Equatable, Sendable {
    public let stamp: SyncStamp
    public let context: ActivityContext
    public let feeling: Feeling

    public init(stamp: SyncStamp = SyncStamp(), context: ActivityContext, feeling: Feeling) {
        self.stamp = stamp
        self.context = context
        self.feeling = feeling
    }

    public func supersedes(_ other: Self?) -> Bool {
        guard let other else { return true }
        guard stamp.eventID != other.stamp.eventID else { return false }
        if other.feeling == .unwell && feeling == .unreported { return false }
        if stamp.timestamp == other.stamp.timestamp, (feeling == .unwell) != (other.feeling == .unwell) {
            return feeling == .unwell
        }
        return stamp > other.stamp
    }
}

public extension QuickCheckSummary {
    func supersedes(_ previous: Self?, stamp: SyncStamp, previousStamp: SyncStamp?) -> Bool {
        SyncedQuickCheck(stamp: stamp, summary: self)
            .supersedes(previousSampledAt: previous?.sampledAt, previousStamp: previousStamp)
    }
}

public extension SyncedQuickCheck {
    func supersedes(previousSampledAt: Date?, previousStamp: SyncStamp?) -> Bool {
        guard previousStamp?.eventID != stamp.eventID else { return false }
        guard let previousSampledAt else { return true }
        if summary.sampledAt != previousSampledAt { return summary.sampledAt > previousSampledAt }
        return previousStamp.map { stamp > $0 } ?? true
    }
}
