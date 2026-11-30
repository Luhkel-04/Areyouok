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
    public enum Impact: Sendable { case favorable, neutral, mild, marked, noBonus, unavailable }
    public let metric: Metric
    public let dimension: Dimension
    public let sampledAt: Date?
    public let freshness: Freshness
    public let value: Double?
    public let sampleCount: Int
    public let hrvWindowCount: Int
    public let estimatedNight: Bool
    public let deviation: Double?
    public let baseline: PersonalBaseline.Entry
    public var baselineDays: Int { baseline.days }
    public let influence: Double  // Freshness only. Dimension confidence is independent of metric weights.
    public let impact: Impact
    public let scoreChange: Double
    public var penalty: Double { max(0, -scoreChange) }
    fileprivate let adverseExcess: Double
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
        guard let latest = evidence.filter({ $0.metric.isHRV }).compactMap(\.sampledAt).max() else { return true }
        return assessedAt.timeIntervalSince(latest) > 7200
    }
}

public enum LocalVitalityEngine {
    private static let anchor = 84.0
    private struct Slot {
        let metric: Metric
        let weight: Double
        init(_ metric: Metric, _ weight: Double) {
            self.metric = metric
            self.weight = weight
        }
    }
    private static let sleep = [Slot(.sleepMinutes, 0.70), Slot(.awakeMinutes, 0.30)]
    private static let night = [Slot(.hrvRMSSD, 0.38), Slot(.heartRate, 0.19), Slot(.restingHeartRate, 0.11),
                                Slot(.respiratoryRate, 0.13), Slot(.wristTemperature, 0.13), Slot(.oxygenPercent, 0.06)]
    private static let daytime = [Slot(.heartRate, 0.50), Slot(.hrvSDNN, 0.50)]

    public static func assess(_ input: AssessmentInput, baseline: PersonalBaseline, profile: UserProfile = .default,
                              at now: Date, calendar: Calendar) -> VitalitySnapshot {
        let check = input.quickCheck.flatMap { $0.sampledAt <= now ? $0 : nil }
        var samples = input.samples
        if let check { samples.append(MetricSample(.heartRate, check.meanBPM, at: check.sampledAt)) }
        let groups = Dictionary(grouping: samples.filter { $0.eligible && $0.sampledAt <= now }, by: \.metric)
        var evidence: [MetricEvidence] = [], subscores: [Dimension: Double] = [:]
        var drivers: [(MetricEvidence, Double)] = []
        var total = 0.0, totalWeight = 0.0
        for (dimension, slots) in [(Dimension.sleep, sleep), (.nightVitals, night), (.daytime, daytime)] {
            var weightSum = 0.0, changes = 0.0, confidence = 0.0
            var losses: [(MetricEvidence, Double)] = []
            var anomalies: [Metric: Double] = [:]
            for slot in slots {
                func read(_ metric: Metric) -> MetricEvidence {
                    makeEvidence(groups[metric, default: []], metric: metric, dimension: dimension,
                                 baseline: baseline, profile: profile, at: now, calendar: calendar)
                }
                var item = read(slot.metric)
                if slot.metric == .hrvRMSSD, item.influence == 0 {
                    let sdnn = read(.hrvSDNN)
                    if sdnn.sampledAt != nil || item.sampledAt == nil { item = sdnn }
                }
                evidence.append(item)
                guard item.influence > 0 else { continue }
                var metricWeight = slot.weight
                if item.metric == .hrvRMSSD {
                    let share = slot.weight + 0.10 * recoverySupport(windows: item.hrvWindowCount)
                    // Express the new share relative to the unchanged weights of the other slots.
                    metricWeight = (1 - slot.weight) * share / (1 - share)
                }
                let weight = item.influence * metricWeight
                weightSum += weight
                changes += weight * item.scoreChange
                confidence = max(confidence, item.influence)
                if dimension == .nightVitals {
                    let group: Metric = item.metric == .restingHeartRate ? .heartRate : item.metric
                    anomalies[group] = max(anomalies[group] ?? 0, item.adverseExcess)
                }
                if item.penalty > 0 { losses.append((item, item.penalty * weight)) }
            }
            guard weightSum > 0 else { continue }
            let extra = anomalies.values.sorted(by: >).dropFirst().reduce(0) { $0 + 2 * smoothstep($1 - 1.5) }
            let subscore = min(100, max(0, anchor + changes / weightSum - min(6, extra)))
            subscores[dimension] = subscore
            let weight = dimension.weight * confidence
            drivers += losses.map { ($0.0, $0.1 / weightSum * weight) }
            total += subscore * weight
            totalWeight += weight
        }
        return VitalitySnapshot(assessedAt: now, score: totalWeight > 0 ? Int((total / totalWeight).rounded()) : nil,
                                subscores: subscores, evidence: evidence,
                                keyDrivers: drivers.sorted { $0.1 > $1.1 }.prefix(3).map(\.0),
                                feeling: input.feeling, context: input.context, quickCheck: check)
    }

    private static func makeEvidence(_ samples: [MetricSample], metric: Metric, dimension: Dimension,
                                     baseline: PersonalBaseline, profile: UserProfile, at now: Date,
                                     calendar: Calendar) -> MetricEvidence {
        let period: SamplePeriod = dimension == .daytime || metric == .restingHeartRate ? .daytime : .night
        let matching = samples.filter { metric == .restingHeartRate || $0.period == period }
        let selected: [MetricSample]
        if dimension == .daytime {
            selected = matching.max(by: MetricSample.earlier).map { [$0] } ?? []
        } else {
            let days = Dictionary(grouping: matching) { $0.referenceDay(in: calendar, sleepSchedule: profile.sleepSchedule) }
            let today = calendar.startOfDay(for: now)
            let day = days[today] != nil ? today : days.keys.filter { $0 < today }.max()
            selected = day.flatMap { days[$0] } ?? []
        }
        let latest = selected.max(by: MetricSample.earlier)
        let freshness = Freshness.classify(latest, at: now, calendar: calendar, sleepSchedule: profile.sleepSchedule)
        let day = latest?.referenceDay(in: calendar, sleepSchedule: profile.sleepSchedule)
        let entry = baseline.entry(for: metric, period: period, referenceDay: day)
        let summary = modeledSummary(selected)
        let value = summary.map { metric.physical($0.value) }
        let deviation = value.flatMap { baseline.deviation(for: metric, value: $0, period: period, referenceDay: day) }
        var influence = 0.0
        var change = 0.0, adverse = 0.0
        var impact = MetricEvidence.Impact.unavailable
        if let latest, let value, let deviation, let center = entry.center {
            if metric == .restingHeartRate {
                influence = Freshness.dailyWeight(latest, at: now, calendar: calendar)
            } else if dimension == .daytime {
                influence = Freshness.daytimeWeight(age: now.timeIntervalSince(latest.sampledAt))
            } else if freshness == .overnight { influence = 1 }
            if influence > 0 {
                (change, adverse, impact) = response(metric: metric, z: deviation, value: value, center: center,
                                                     scale: entry.scale, count: selected.count, period: period,
                                                     windows: summary?.windows ?? 0, profile: profile)
            }
        }
        return .init(metric: metric, dimension: dimension, sampledAt: latest?.sampledAt, freshness: freshness,
                     value: value, sampleCount: selected.count, hrvWindowCount: summary?.windows ?? 0,
                     estimatedNight: selected.contains(where: \.estimatedNight),
                     deviation: deviation, baseline: entry, influence: influence, impact: impact,
                     scoreChange: change, adverseExcess: adverse)
    }

    private static func smoothstep(_ value: Double) -> Double {
        let u = min(1, max(0, value))
        return u * u * (3 - 2 * u)
    }

    private static func response(metric: Metric, z: Double, value: Double, center: Double,
                                 scale: Double, count: Int, period: SamplePeriod, windows: Int,
                                 profile: UserProfile) -> (Double, Double, MetricEvidence.Impact) {
        var adverse = 0.0, positive = 0.0, bonusWeight = 1.0
        switch metric {
        case .hrvRMSSD, .hrvSDNN:
            adverse = -z - 0.5
            positive = z - 0.5
        case .heartRate, .restingHeartRate:
            adverse = z - 0.5
            if period == .night || metric == .restingHeartRate {
                positive = -z - 0.5
                bonusWeight = 1 - smoothstep(-z - 2)
            }
        case .sleepMinutes:
            adverse = -z - 0.5
            let range = PopulationReference.sleepBonusRange(for: profile)
            positive = (min(range.upperBound, value) - max(range.lowerBound, center)) / scale - 0.5
        case .awakeMinutes: adverse = z - 0.5
        case .respiratoryRate, .wristTemperature: adverse = abs(z) - 0.5
        case .oxygenPercent: adverse = max(-z - 1.5, count >= 3 ? (92 - value) / 2 : 0)
        }
        adverse = max(0, adverse)
        positive = max(0, positive)
        let a2 = adverse * adverse, p2 = positive * positive
        let baselineLoss = anchor * a2 / (a2 + 4)
        let bonus = metric == .hrvRMSSD ? rmssdRecoveryBonus(positiveExcess: positive, windows: windows)
            : 16 * bonusWeight * p2 / (p2 + 0.36)
        let change = bonus - baselineLoss
        let impact: MetricEvidence.Impact
        if adverse >= 1.5 { impact = .marked }
        else if adverse > 0 { impact = .mild }
        else if change > 0 { impact = .favorable }
        else if abs(z) > 0.5 { impact = .noBonus }
        else { impact = .neutral }
        return (change, adverse, impact)
    }

    private static func recoverySupport(windows: Int) -> Double {
        smoothstep(Double(windows - 5) / 43)
    }

    private static func rmssdRecoveryBonus(positiveExcess: Double, windows: Int) -> Double {
        let squared = positiveExcess * positiveExcess
        let halfSaturationSquared = 0.36 - 0.11 * recoverySupport(windows: windows)
        return (100 - anchor) * squared / (squared + halfSaturationSquared)
    }
}
