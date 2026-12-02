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

    public init?(advice: VitalityAdvice, level: VitalityLevel?, check: SyncedSelfCheck?, at date: Date) {
        guard let level, let check, check.feeling != .unreported, check.feeling != .unwell,
              advice.cautionLevel != .safetyAlert else { return nil }
        let title = advice.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 100, !title.contains(where: \.isNewline) else { return nil }
        headline = title
        cautionLevel = advice.cautionLevel
        generatedAt = date
        self.level = level
        feeling = check.feeling
        selfCheckID = check.stamp.eventID
    }

    public func matches(level: VitalityLevel?, check: SyncedSelfCheck?, at now: Date, calendar: Calendar) -> Bool {
        self.level == level && check?.stamp.eventID == selfCheckID && check?.feeling == feeling
            && feeling != .unwell && feeling != .unreported && cautionLevel != .safetyAlert
            && generatedAt <= now && now.timeIntervalSince(generatedAt) < 3600
            && calendar.isDate(generatedAt, inSameDayAs: now)
    }
}

public struct PhoneState: Codable, Equatable, Sendable {
    public let preferences: SyncedPreferences
    public let check: SyncedSelfCheck?
    public let advice: SyncedHeadline?

    public init(profile: UserProfile, check: SyncedSelfCheck?, advice: SyncedHeadline?) {
        preferences = SyncedPreferences(profile)
        self.check = check
        self.advice = advice
    }
}

public struct SyncPayload: Codable, Equatable, Sendable {
    public enum Body: Codable, Equatable, Sendable {
        case phone(PhoneState)
        case selfCheck(context: ActivityContext, feeling: Feeling)
        case quickCheck(QuickCheckSummary)
        case receipt(UUID)
    }
    public enum Invalid: Error { case version, data }

    public let version: Int
    public let stamp: SyncStamp
    public let body: Body

    public init(_ body: Body, stamp: SyncStamp = SyncStamp()) {
        version = 1
        self.stamp = stamp
        self.body = body
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 1 else { throw Invalid.version }
        let stamp = try fields.decode(SyncStamp.self, forKey: .stamp)
        let body = try fields.decode(Body.self, forKey: .body)
        switch body {
        case .phone(let state):
            guard state.preferences.profile.isOlderAdult == state.preferences.isOlderAdult,
                  state.check.map({ $0.stamp.timestamp <= stamp.timestamp }) ?? true else { throw Invalid.data }
            if let advice = state.advice {
                guard advice.matches(level: advice.level, check: state.check, at: advice.generatedAt, calendar: .current),
                      advice.generatedAt <= stamp.timestamp, !advice.headline.isEmpty, advice.headline.count <= 100,
                      !advice.headline.contains(where: \.isNewline) else { throw Invalid.data }
            }
        case .quickCheck(let summary):
            guard summary.sampledAt <= stamp.timestamp else { throw Invalid.data }
        case .selfCheck(_, let feeling):
            guard feeling != .unreported else { throw Invalid.data }
        case .receipt: break
        }
        self.init(body, stamp: stamp)
    }
}
