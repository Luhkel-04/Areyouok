import Foundation

/// Sleep and awake durations use minutes, HR uses bpm, HRV uses ms,
/// respiration uses breaths/min, oxygen uses percent (0...100), temperature uses °C.
public enum Metric: String, CaseIterable, Codable, Sendable {
    case sleepMinutes, awakeMinutes, restingHeartRate, respiratoryRate, oxygenPercent
    case wristTemperature, heartRate, hrvSDNN, hrvRMSSD

    var isHRV: Bool { self == .hrvSDNN || self == .hrvRMSSD }

    public func accepts(_ value: Double) -> Bool {
        guard value.isFinite else { return false }
        switch self {
        case .sleepMinutes, .awakeMinutes: return (0...1440).contains(value)
        case .oxygenPercent: return value > 0 && value <= 100
        case .wristTemperature: return (0...60).contains(value)
        case .heartRate, .restingHeartRate: return value > 0 && value <= 350
        case .respiratoryRate: return value > 0 && value <= 150
        case .hrvSDNN, .hrvRMSSD: return value > 0 && value <= 2000
        }
    }
}

public enum SamplePeriod: String, Codable, Sendable { case daytime, night }

public struct MetricSample: Sendable {
    public let metric: Metric
    public let value: Double
    public let sampledAt: Date
    public let period: SamplePeriod
    /// Wake date for a known sleep episode, or source date for a daily resting HR record.
    public let referenceDate: Date?
    public let estimatedNight: Bool

    public init(_ metric: Metric, _ value: Double, at sampledAt: Date, period: SamplePeriod = .daytime,
                referenceDate: Date? = nil, estimatedNight: Bool = false) {
        self.metric = metric
        self.value = value
        self.sampledAt = sampledAt
        self.period = period
        self.referenceDate = referenceDate
        self.estimatedNight = estimatedNight
    }
}

public enum ActivityContext: String, Codable, Sendable {
    case work, fitness, outdoors, rest, other

    public static let customContextCharacterLimit = 20

    public func normalizedCustomContext(_ text: String?) -> String? {
        guard self == .other, let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(trimmed.prefix(Self.customContextCharacterLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? nil : limited
    }
}

public enum Feeling: String, Codable, Sendable { case unreported, great, normal, tired, unwell }

/// Optional stage durations from the same night as the aggregated sleep sample.
public struct SleepStages: Sendable {
    public let coreMinutes: Double
    public let deepMinutes: Double
    public let remMinutes: Double

    public init?(coreMinutes: Double, deepMinutes: Double, remMinutes: Double) {
        guard Metric.sleepMinutes.accepts(coreMinutes + deepMinutes + remMinutes),
              [coreMinutes, deepMinutes, remMinutes].allSatisfy(Metric.sleepMinutes.accepts)
        else { return nil }
        self.coreMinutes = coreMinutes
        self.deepMinutes = deepMinutes
        self.remMinutes = remMinutes
    }
}

public struct QuickCheckSummary: Codable, Equatable, Sendable {
    public let sampledAt: Date
    public let meanBPM: Double
    public let peakBPM: Double
    public let standardDeviationBPM: Double
    public let changeBPM: Double

    public init?(at sampledAt: Date, meanBPM: Double, peakBPM: Double,
                 standardDeviationBPM: Double, changeBPM: Double) {
        guard Metric.heartRate.accepts(meanBPM), Metric.heartRate.accepts(peakBPM),
              peakBPM >= meanBPM, (0...peakBPM).contains(standardDeviationBPM),
              abs(changeBPM) <= peakBPM else { return nil }
        self.sampledAt = sampledAt
        self.meanBPM = meanBPM
        self.peakBPM = peakBPM
        self.standardDeviationBPM = standardDeviationBPM
        self.changeBPM = changeBPM
    }
}

public struct NapSummary: Sendable {
    public let interval: DateInterval
    public let asleepMinutes: Double

    public init?(interval: DateInterval, asleepMinutes: Double) {
        guard Metric.sleepMinutes.accepts(asleepMinutes), asleepMinutes > 0,
              asleepMinutes * 60 <= interval.duration else { return nil }
        self.interval = interval
        self.asleepMinutes = asleepMinutes
    }
}

public struct AssessmentInput: Sendable {
    public let samples: [MetricSample]
    public let sleepStages: SleepStages?
    public let quickCheck: QuickCheckSummary?
    public let mainSleep: DateInterval?
    public let nap: NapSummary?
    public let workouts: [WorkoutRecord]
    public let activityBuckets: [ActivityBucket]
    public let dailyBasalEnergyKcal: Double?
    /// In-memory age for estimating workout heart rate reserve.
    let workoutAge: Int?
    public let context: ActivityContext
    public let feeling: Feeling

    public init(samples: [MetricSample] = [], sleepStages: SleepStages? = nil,
                quickCheck: QuickCheckSummary? = nil, context: ActivityContext = .other,
                feeling: Feeling = .unreported, mainSleep: DateInterval? = nil, nap: NapSummary? = nil,
                workouts: [WorkoutRecord] = [], workoutAge: Int? = nil,
                activityBuckets: [ActivityBucket] = [], dailyBasalEnergyKcal: Double? = nil) {
        self.samples = samples
        self.sleepStages = sleepStages
        self.quickCheck = quickCheck
        self.mainSleep = mainSleep
        self.nap = nap
        self.workouts = workouts
        self.activityBuckets = activityBuckets
        self.dailyBasalEnergyKcal = dailyBasalEnergyKcal
        self.workoutAge = workoutAge.flatMap { (18...120).contains($0) ? $0 : nil }
        self.context = context
        self.feeling = feeling
    }
}

extension QuickCheckSummary {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let summary = try Self(at: fields.decode(Date.self, forKey: .sampledAt),
                                     meanBPM: fields.decode(Double.self, forKey: .meanBPM),
                                     peakBPM: fields.decode(Double.self, forKey: .peakBPM),
                                     standardDeviationBPM: fields.decode(Double.self, forKey: .standardDeviationBPM),
                                     changeBPM: fields.decode(Double.self, forKey: .changeBPM)) else {
            throw SyncPayload.Invalid.data
        }
        self = summary
    }
}
