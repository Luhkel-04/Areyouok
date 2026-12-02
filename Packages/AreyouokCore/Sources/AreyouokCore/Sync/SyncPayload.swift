import Foundation

public struct SyncedPreferences: Codable, Equatable, Sendable {
    public let ageBand: AgeBand
    public let sex: BiologicalSex
    public let isOlderAdult: Bool
    public let sleepSchedule: SleepSchedule?

    public init(_ profile: UserProfile) {
        ageBand = profile.ageBand
        sex = profile.sex
        isOlderAdult = profile.isOlderAdult
        sleepSchedule = profile.sleepSchedule
    }

    public var profile: UserProfile {
        .init(ageBand: ageBand, sex: sex, sleepSchedule: sleepSchedule, isOlderAdult: isOlderAdult)
    }
}

public struct SyncedHeadline: Codable, Equatable, Sendable {
    public let headline: String
    public let cautionLevel: CautionLevel
    public let generatedAt: Date
    public let level: VitalityLevel
    public let feeling: Feeling
    public let selfCheckID: UUID
    public private(set) var summary: String?
    public private(set) var actionAdvice: [String]?
    public private(set) var mismatchInsight: String?
    public private(set) var dataConfidenceNote: String?

    public init?(advice: VitalityAdvice, level: VitalityLevel?, check: SyncedSelfCheck?, at date: Date) {
        guard let level, let check, check.feeling != .unreported, check.feeling != .unwell,
              advice.cautionLevel != .safetyAlert else { return nil }
        let title = syncText(advice.headline, bytes: 300)
        guard !title.isEmpty else { return nil }
        headline = String(title.prefix(100))
        cautionLevel = advice.cautionLevel
        generatedAt = date
        self.level = level
        feeling = check.feeling
        selfCheckID = check.stamp.eventID
        summary = syncText(advice.summary, bytes: 600)
        actionAdvice = advice.actionAdvice.prefix(2).map { syncText($0, bytes: 300) }.filter { !$0.isEmpty }
        mismatchInsight = advice.mismatchInsight.map { syncText($0, bytes: 400) }
        dataConfidenceNote = syncText(advice.dataConfidenceNote, bytes: 300)
    }

    public func matches(level: VitalityLevel?, check: SyncedSelfCheck?, at now: Date, calendar: Calendar) -> Bool {
        self.level == level && check?.stamp.eventID == selfCheckID && check?.feeling == feeling
            && feeling != .unwell && feeling != .unreported && cautionLevel != .safetyAlert
            && SyncPayload.accepts(generatedAt, relativeTo: now) && now.timeIntervalSince(generatedAt) < 3600
            && calendar.isDate(min(now, generatedAt), inSameDayAs: now)
    }

    mutating func removeDetails() -> Bool {
        guard summary != nil || actionAdvice != nil || mismatchInsight != nil || dataConfidenceNote != nil else { return false }
        summary = nil
        actionAdvice = nil
        mismatchInsight = nil
        dataConfidenceNote = nil
        return true
    }

    var fitsFieldLimits: Bool {
        headline.count <= 100 && !headline.isEmpty && !headline.contains(where: \.isNewline)
            && (summary?.utf8.count ?? 0) <= 600 && (mismatchInsight?.utf8.count ?? 0) <= 400
            && (dataConfidenceNote?.utf8.count ?? 0) <= 300
            && (actionAdvice?.count ?? 0) <= 2 && (actionAdvice?.allSatisfy { $0.utf8.count <= 300 } ?? true)
    }
}

public struct PhoneState: Codable, Equatable, Sendable {
    public let preferences: SyncedPreferences
    public let check: SyncedSelfCheck?
    public fileprivate(set) var advice: SyncedHeadline?
    public fileprivate(set) var history: SyncedHistory?

    public init(profile: UserProfile, check: SyncedSelfCheck?, advice: SyncedHeadline?, history: SyncedHistory? = nil) {
        preferences = SyncedPreferences(profile)
        self.check = check
        self.advice = advice
        self.history = history
    }
}

public struct SyncedQuickCheck: Codable, Equatable, Sendable {
    public let stamp: SyncStamp
    public let summary: QuickCheckSummary

    public init(stamp: SyncStamp, summary: QuickCheckSummary) {
        self.stamp = stamp
        self.summary = summary
    }

    /// Keep the original ordering information. The scoring copy needs a local sample time.
    public func summaryForScoring(at now: Date) -> QuickCheckSummary? {
        guard SyncPayload.accepts(stamp.timestamp, relativeTo: now),
              SyncPayload.accepts(summary.sampledAt, relativeTo: now) else { return nil }
        return QuickCheckSummary(at: min(summary.sampledAt, now), meanBPM: summary.meanBPM,
                                 peakBPM: summary.peakBPM, standardDeviationBPM: summary.standardDeviationBPM,
                                 changeBPM: summary.changeBPM)
    }
}

public struct WatchState: Codable, Equatable, Sendable {
    public var quickCheck: SyncedQuickCheck?
    public var selfCheck: SyncedSelfCheck?

    public init(quickCheck: SyncedQuickCheck? = nil, selfCheck: SyncedSelfCheck? = nil) {
        self.quickCheck = quickCheck
        self.selfCheck = selfCheck
    }

    /// A full-state resend carries the original IDs. Apply a safety report before scoring.
    public var events: [SyncPayload] {
        let check = selfCheck.map { SyncPayload(.selfCheck(context: $0.context, feeling: $0.feeling), stamp: $0.stamp) }
        let quick = quickCheck.map { SyncPayload(.quickCheck($0.summary), stamp: $0.stamp) }
        return (selfCheck?.feeling == .unwell ? [check, quick] : [quick, check]).compactMap { $0 }
    }
}

public struct SyncPayload: Codable, Equatable, Sendable {
    public enum Body: Codable, Equatable, Sendable {
        case phone(PhoneState)
        case watch(WatchState)
        case selfCheck(context: ActivityContext, feeling: Feeling)
        case quickCheck(QuickCheckSummary)
        case receipt(UUID)
    }
    public enum Invalid: Error { case version, data, size }

    public static let maxWireBytes = 16_384
    public static let clockTolerance: TimeInterval = 60
    public let version: Int
    public let stamp: SyncStamp
    public let body: Body

    public init(_ body: Body, stamp: SyncStamp = SyncStamp()) {
        version = 1
        self.stamp = stamp
        self.body = body
    }

    public static func accepts(_ timestamp: Date, relativeTo now: Date) -> Bool {
        timestamp.timeIntervalSinceReferenceDate.isFinite && timestamp.timeIntervalSince(now) <= clockTolerance
    }

    public func wireData() throws -> Data {
        let encoder = JSONEncoder()
        let initial = try encoder.encode(self)
        guard initial.count > Self.maxWireBytes else { return initial }
        guard case .phone(var state) = body else { throw Invalid.size }
        while true {
            if state.history?.trimForWire() == true || state.advice?.removeDetails() == true {
                let data = try encoder.encode(SyncPayload(.phone(state), stamp: stamp))
                if data.count <= Self.maxWireBytes { return data }
            } else { throw Invalid.size }
        }
    }

    public static func decodeWire(_ data: Data, at now: Date) throws -> Self {
        guard data.count <= maxWireBytes else { throw Invalid.size }
        let payload = try JSONDecoder().decode(Self.self, from: data)
        guard accepts(payload.stamp.timestamp, relativeTo: now) else { throw Invalid.data }
        return payload
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 1 else { throw Invalid.version }
        let stamp = try fields.decode(SyncStamp.self, forKey: .stamp)
        let body = try fields.decode(Body.self, forKey: .body)
        guard stamp.timestamp.timeIntervalSinceReferenceDate.isFinite else { throw Invalid.data }
        switch body {
        case .phone(let state):
            guard state.preferences.profile.isOlderAdult == state.preferences.isOlderAdult,
                  state.check.map({ Self.accepts($0.stamp.timestamp, relativeTo: stamp.timestamp) }) ?? true else { throw Invalid.data }
            if let advice = state.advice {
                guard advice.matches(level: advice.level, check: state.check, at: advice.generatedAt, calendar: .current),
                      Self.accepts(advice.generatedAt, relativeTo: stamp.timestamp), advice.fitsFieldLimits else { throw Invalid.data }
            }
        case .watch(let state):
            if let check = state.selfCheck {
                guard check.feeling != .unreported, Self.accepts(check.stamp.timestamp, relativeTo: stamp.timestamp) else { throw Invalid.data }
            }
            if let quick = state.quickCheck {
                guard Self.accepts(quick.stamp.timestamp, relativeTo: stamp.timestamp),
                      Self.accepts(quick.summary.sampledAt, relativeTo: quick.stamp.timestamp) else { throw Invalid.data }
            }
        case .quickCheck(let summary):
            guard Self.accepts(summary.sampledAt, relativeTo: stamp.timestamp) else { throw Invalid.data }
        case .selfCheck(_, let feeling):
            guard feeling != .unreported else { throw Invalid.data }
        case .receipt: break
        }
        self.init(body, stamp: stamp)
    }
}
