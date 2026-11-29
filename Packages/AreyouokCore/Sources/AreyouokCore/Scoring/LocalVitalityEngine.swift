import Foundation

public enum Dimension: String, Codable, CaseIterable, Sendable {
    case sleep, nightVitals, daytime
    var weight: Double { self == .daytime ? 0.30 : 0.35 }
}

public enum VitalityLevel: String, Codable, Sendable {
    case peak, good, moderate, rest
    public init(score: Int) {
        switch score {
        case 85...: self = .peak
        case 65...: self = .good
        case 40...: self = .moderate
        default: self = .rest
        }
    }
}

public struct MetricEvidence: Sendable {
    public let metric: Metric
    public let dimension: Dimension
    public let sampledAt: Date?
    public let freshness: Freshness
    public let deviation: Double?
    public let baselineDays: Int
    public let influence: Double
    public let penalty: Double
}

public struct VitalitySnapshot: Sendable {
    public let assessedAt: Date
    public let score: Int?
    public var level: VitalityLevel? { score.map(VitalityLevel.init) }
    public let subscores: [Dimension: Double]
    public let evidence: [MetricEvidence]
    public let keyDrivers: [MetricEvidence]
    public let feeling: Feeling
    public let context: ActivityContext
    public let quickCheck: QuickCheckSummary?

    public var suggestsBreathingCheck: Bool {
        guard let latest = evidence.filter({ $0.metric == .hrvSDNN }).compactMap(\.sampledAt).max()
        else { return true }
        return assessedAt.timeIntervalSince(latest) > 7200
    }
}

public enum LocalVitalityEngine {
    public static func assess(_ input: AssessmentInput, baseline: PersonalBaseline,
                              at now: Date, calendar: Calendar) -> VitalitySnapshot {
        var samples = input.samples
        let check = input.quickCheck.flatMap { $0.sampledAt <= now ? $0 : nil }
        if let check {
            samples.append(MetricSample(.heartRate, check.meanBPM, at: check.sampledAt))
        }

        var evidence: [MetricEvidence] = []
        for metric in Metric.allCases {
            let valid = samples.filter { $0.metric == metric && metric.accepts($0.value) && $0.sampledAt <= now }
            let groups = Dictionary(grouping: valid, by: dimension)
            for dimension in Dimension.allCases {
                guard let latest = groups[dimension]?.max(by: earlier) else { continue }
                let freshness = Freshness.classify(latest, at: now, calendar: calendar)
                let deviation = baseline.deviation(for: metric, value: latest.value, period: latest.period)
                let weight = latest.period == .night
                    ? (freshness == .overnight ? 1.0 : 0.0)
                    : Freshness.daytimeWeight(age: now.timeIntervalSince(latest.sampledAt))
                evidence.append(.init(metric: metric, dimension: dimension, sampledAt: latest.sampledAt,
                                      freshness: freshness, deviation: deviation,
                                      baselineDays: baseline.entry(for: metric, period: latest.period).days,
                                      influence: deviation == nil ? 0 : weight,
                                      penalty: deviation.map { penalty(metric: metric, deviation: $0) } ?? 0))
            }
            if valid.isEmpty {
                evidence.append(.init(metric: metric, dimension: defaultDimension(metric), sampledAt: nil,
                                      freshness: .missing, deviation: nil, baselineDays: baseline.entry(for: metric).days,
                                      influence: 0, penalty: 0))
            }
        }

        let contributing = evidence.filter { $0.influence > 0 }
        var subscores: [Dimension: Double] = [:]
        var weightedScore = 0.0
        var totalWeight = 0.0
        for dimension in Dimension.allCases {
            let items = contributing.filter { $0.dimension == dimension }
            guard !items.isEmpty else { continue }
            let sum = items.reduce(0) { $0 + $1.influence }
            let loss = items.reduce(0) { $0 + $1.penalty * $1.influence } / sum
            let anomalies = items.filter { $0.penalty * $0.influence >= 20 }.count
            let additionalLoss = dimension == .nightVitals ? Double(max(0, anomalies - 1)) * 5 : 0
            let subscore = max(0, 100 - loss - additionalLoss)
            subscores[dimension] = subscore
            let weight = dimension.weight * (items.map(\.influence).max() ?? 0)
            weightedScore += subscore * weight
            totalWeight += weight
        }
        let drivers = contributing.filter { $0.penalty > 0 }.sorted {
            $0.penalty * $0.influence > $1.penalty * $1.influence
        }
        return VitalitySnapshot(assessedAt: now, score: totalWeight > 0 ? Int((weightedScore / totalWeight).rounded()) : nil,
                                subscores: subscores, evidence: evidence, keyDrivers: Array(drivers.prefix(3)),
                                feeling: input.feeling, context: input.context, quickCheck: check)
    }

    private static func earlier(_ lhs: MetricSample, _ rhs: MetricSample) -> Bool {
        if lhs.sampledAt != rhs.sampledAt { return lhs.sampledAt < rhs.sampledAt }
        if lhs.period != rhs.period { return lhs.period == .daytime }
        return lhs.value < rhs.value
    }

    private static func defaultDimension(_ metric: Metric) -> Dimension {
        switch metric {
        case .sleepMinutes, .awakeMinutes: return .sleep
        case .heartRate, .hrvSDNN: return .daytime
        default: return .nightVitals
        }
    }

    private static func dimension(_ sample: MetricSample) -> Dimension {
        if sample.period == .night && defaultDimension(sample.metric) == .daytime { return .nightVitals }
        return defaultDimension(sample.metric)
    }

    private static func penalty(metric: Metric, deviation: Double) -> Double {
        let adverse: Double
        switch metric {
        case .sleepMinutes, .hrvSDNN, .oxygenPercent: adverse = -deviation
        case .wristTemperature, .respiratoryRate: adverse = abs(deviation)
        case .awakeMinutes, .restingHeartRate, .heartRate: adverse = deviation
        }
        return min(100, max(0, adverse) * 20)
    }
}
