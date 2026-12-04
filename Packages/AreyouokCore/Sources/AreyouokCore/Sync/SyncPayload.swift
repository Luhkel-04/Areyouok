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

public struct SyncedAssessment: Codable, Equatable, Sendable {
    public static let offlineGrace: TimeInterval = 15 * 60

    public let assessedAt: Date
    public let score: Int?
    public let subscores: [Dimension: Double]
    public let effectiveWeights: [Dimension: Double]
    public let nightGateActiveMetrics: [Metric]
    public let isLowConfidence: Bool
    public let feeling: Feeling
    public let context: ActivityContext
    public let checkID: UUID?
    public let quickCheckSampledAt: Date?
    public let latestDaytimeSampleAt: Date?
    public let latestSampleAt: Date?
    public let latestHRVSampleAt: Date?
    let oldestDaytimeSampleAt: Date?
    public fileprivate(set) var workoutLoad: WorkoutLoadSnapshot?
    let workoutEvidenceAt: Date?
    // The phone may have processed the detection and used a newer passive reading.
    public let quickCheckID: UUID?

    public init(_ snapshot: VitalitySnapshot, checkID: UUID? = nil, quickCheckID: UUID? = nil) {
        assessedAt = snapshot.assessedAt
        score = snapshot.score
        subscores = snapshot.subscores
        effectiveWeights = snapshot.effectiveWeights
        nightGateActiveMetrics = snapshot.nightGate.activeMetrics
        isLowConfidence = snapshot.isLowConfidence
        feeling = snapshot.feeling
        context = snapshot.context
        self.checkID = checkID
        quickCheckSampledAt = snapshot.quickCheck?.sampledAt
        let active = snapshot.contributingEvidence
        let daytimeTimes = active.filter { $0.dimension == .daytime }.compactMap(\.sampledAt)
        latestDaytimeSampleAt = daytimeTimes.max()
        oldestDaytimeSampleAt = daytimeTimes.min()
        workoutLoad = snapshot.workoutLoad
        workoutEvidenceAt = snapshot.workoutEvidenceAt
        latestSampleAt = (active.compactMap(\.sampledAt) + [workoutEvidenceAt].compactMap { $0 }).max()
        latestHRVSampleAt = snapshot.evidence.filter { $0.metric.isHRV }.compactMap(\.sampledAt).max()
        self.quickCheckID = quickCheckID
    }

    /// The watch has the phone's result, without its per-metric scoring evidence.
    public var snapshot: VitalitySnapshot {
        VitalitySnapshot(assessedAt: assessedAt,
                         nightGate: .init(activeMetrics: nightGateActiveMetrics, loss: 0, concurrentLoss: 0),
                         napPoints: 0, workoutLoad: workoutLoad, workoutEvidenceAt: workoutEvidenceAt,
                         isLowConfidence: isLowConfidence, score: score, subscores: subscores,
                         effectiveWeights: effectiveWeights, evidence: [], keyDrivers: [],
                         feeling: feeling, context: context, quickCheck: nil)
    }

    public func matches(_ check: SyncedSelfCheck?) -> Bool {
        checkID == check?.stamp.eventID && feeling == (check?.feeling ?? .unreported)
            && context == (check?.context ?? .other)
    }

    func isValid(at now: Date) -> Bool {
        let samples = [quickCheckSampledAt, latestDaytimeSampleAt, oldestDaytimeSampleAt,
                       latestSampleAt, latestHRVSampleAt, workoutEvidenceAt, workoutLoad?.latestWorkoutEndedAt,
                       workoutLoad?.latestImplicitActivityEndedAt]
            .compactMap { $0 }
        return SyncPayload.accepts(assessedAt, relativeTo: now)
            && samples.allSatisfy {
                SyncPayload.accepts($0, relativeTo: assessedAt) && SyncPayload.accepts($0, relativeTo: now)
            }
            && (score.map { (0...100).contains($0) } ?? true)
            && subscores.values.allSatisfy { (0...100).contains($0) }
            && effectiveWeights.values.allSatisfy { (0...1).contains($0) }
            && workoutLoad?.isValid != false
            && nightGateActiveMetrics.count == Set(nightGateActiveMetrics).count
    }

    public func canUse(at now: Date, calendar: Calendar, isReachable: Bool,
                       phoneCheck: SyncedSelfCheck?, localCheck: SyncedSelfCheck?,
                       localQuickCheckSampledAt: Date?, localQuickCheckID: UUID?) -> Bool {
        guard isValid(at: now), matches(phoneCheck), calendar.isDate(assessedAt, inSameDayAs: now),
              isReachable || now.timeIntervalSince(assessedAt) <= Self.offlineGrace else { return false }
        if let localCheck, !matches(localCheck),
           localCheck.feeling == .unwell || localCheck.supersedes(phoneCheck) { return false }
        let detectionConfirmed = quickCheckID != nil && quickCheckID == localQuickCheckID
        if let localQuickCheckSampledAt, !detectionConfirmed {
            return quickCheckSampledAt.map { localQuickCheckSampledAt <= $0 } ?? false
        }
        return true
    }
}

public struct PhoneState: Codable, Equatable, Sendable {
    public let preferences: SyncedPreferences
    public let check: SyncedSelfCheck?
    public fileprivate(set) var advice: SyncedHeadline?
    public fileprivate(set) var history: SyncedHistory?
    public fileprivate(set) var assessment: SyncedAssessment?
    public fileprivate(set) var baseline: PersonalBaseline?
    public let checkOrderingTime: Date?

    public init(profile: UserProfile, check: SyncedSelfCheck?, advice: SyncedHeadline?, history: SyncedHistory? = nil,
                assessment: SyncedAssessment? = nil, baseline: PersonalBaseline? = nil,
                checkOrderingTime: Date? = nil) {
        preferences = SyncedPreferences(profile)
        self.check = check
        self.advice = advice
        self.history = history
        self.assessment = assessment
        self.baseline = baseline
        self.checkOrderingTime = checkOrderingTime
    }

    public var orderedCheck: SyncedSelfCheck? {
        guard let check, let checkOrderingTime else { return check }
        return .init(stamp: .init(eventID: check.stamp.eventID, timestamp: checkOrderingTime),
                     context: check.context, feeling: check.feeling)
    }

    public func currentWatchCheck(_ current: SyncedSelfCheck?, previousPhoneCheck: SyncedSelfCheck?) -> SyncedSelfCheck? {
        // A fresh score can repeat a phone check that the user already saw before reporting unwell.
        guard let incoming = orderedCheck, incoming.stamp.eventID != previousPhoneCheck?.stamp.eventID,
              incoming.supersedes(current) else { return current }
        return incoming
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
        case requestSync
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
            if state.history?.trimForWire() != true, state.advice?.removeDetails() != true {
                if state.baseline != nil {
                    state.baseline = nil
                } else if state.assessment?.workoutLoad != nil {
                    state.assessment?.workoutLoad = nil
                } else {
                    throw Invalid.size
                }
            }
            let data = try encoder.encode(SyncPayload(.phone(state), stamp: stamp))
            if data.count <= Self.maxWireBytes { return data }
        }
    }

    public static func decodeWire(_ data: Data, at now: Date) throws -> Self {
        guard data.count <= maxWireBytes else { throw Invalid.size }
        let payload = try JSONDecoder().decode(Self.self, from: data)
        guard accepts(payload.stamp.timestamp, relativeTo: now) else { throw Invalid.data }
        if case .phone(let state) = payload.body {
            guard state.assessment?.isValid(at: now) != false,
                  state.checkOrderingTime.map({ accepts($0, relativeTo: now) }) != false else { throw Invalid.data }
        }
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
            if let time = state.checkOrderingTime {
                guard let check = state.check, time >= check.stamp.timestamp,
                      Self.accepts(time, relativeTo: stamp.timestamp) else { throw Invalid.data }
            }
            if let advice = state.advice {
                guard advice.matches(level: advice.level, check: state.check, at: advice.generatedAt, calendar: .current),
                      Self.accepts(advice.generatedAt, relativeTo: stamp.timestamp), advice.fitsFieldLimits else { throw Invalid.data }
            }
            if let assessment = state.assessment {
                guard assessment.isValid(at: stamp.timestamp), assessment.matches(state.check) else { throw Invalid.data }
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
        case .receipt, .requestSync: break
        }
        self.init(body, stamp: stamp)
    }
}
