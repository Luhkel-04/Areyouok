import Foundation

public enum Dimension: String, Codable, CaseIterable, Sendable {
    case sleep, nightVitals, daytime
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
    public enum Source: String, Sendable { case samples, quickCheck }
    public let source: Source
    public let windowStart: Date?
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
    fileprivate let gateSeverity: Double
}

public struct VitalitySnapshot: Sendable {
    public enum MorningSource: String, Sendable { case sleepAndNightVitals, sleep, nightVitals, intradayOnly }
    public struct NightGate: Sendable {
        public let activeMetrics: [Metric]
        public let loss: Double
        public let concurrentLoss: Double
        public var isActive: Bool { !activeMetrics.isEmpty }
    }

    public let assessedAt: Date
    public let morningBase: Double?
    public let morningSource: MorningSource?
    public let nightGate: NightGate
    public let rawIntradayDelta: Double
    public let intradayDelta: Double
    public let hasIntradayEvidence: Bool
    public let intradayPositiveCapped: Bool
    public let napPoints: Double
    public var isLowConfidence: Bool { morningSource == .intradayOnly }
    public let score: Int?
    public var level: VitalityLevel? { score.map(VitalityLevel.init) }
    public let subscores: [Dimension: Double]
    public let evidence: [MetricEvidence]
    public let keyDrivers: [MetricEvidence]
    public let feeling: Feeling
    public let context: ActivityContext
    public let quickCheck: QuickCheckSummary?

    public func presentationValue(for dimension: Dimension) -> Double? {
        dimension == .daytime ? (hasIntradayEvidence ? intradayDelta : nil) : subscores[dimension]
    }

    public var suggestsBreathingCheck: Bool {
        guard let latest = evidence.filter({ $0.metric.isHRV }).compactMap(\.sampledAt).max() else { return true }
        return assessedAt.timeIntervalSince(latest) > 7200
    }
}

public enum LocalVitalityEngine {
    private static let anchor = 84.0

    public static func assess(_ input: AssessmentInput, baseline: PersonalBaseline, profile: UserProfile = .default,
                              at now: Date, calendar: Calendar) -> VitalitySnapshot {
        let today = calendar.startOfDay(for: now)
        let mainSleep = input.mainSleep.flatMap {
            $0.end <= now && calendar.isDate($0.end, inSameDayAs: now) ? $0 : nil
        }
        let usable = input.samples.filter { $0.eligible && $0.sampledAt <= now }
        let groups = Dictionary(grouping: usable, by: \.metric)

        func referenceDay(_ sample: MetricSample) -> Date {
            sample.referenceDay(in: calendar, sleepSchedule: profile.sleepSchedule)
        }
        let sleepEnd = groups[.sleepMinutes, default: []].filter { referenceDay($0) == today }.map(\.sampledAt).max()
        let wake = mainSleep?.end ?? sleepEnd
            ?? profile.sleepSchedule?.estimatedNightWindow(forWakeDay: today, in: calendar)?.end
            ?? calendar.date(bySettingHour: 6, minute: 0, second: 0, of: today) ?? today
        let morningTime = min(now, wake)

        func overnight(_ metric: Metric, _ dimension: Dimension) -> MetricEvidence {
            let samples = groups[metric, default: []]
            let selected: [MetricSample]
            if metric == .restingHeartRate {
                let days = Dictionary(grouping: samples.filter { $0.sampledAt <= morningTime }, by: referenceDay)
                selected = days.keys.filter { $0 <= today }.max().flatMap { days[$0] } ?? []
            } else {
                let nights = Dictionary(grouping: samples.filter { sample in
                    guard sample.period == .night else { return false }
                    guard let mainSleep, referenceDay(sample) == today, metric != .wristTemperature else { return true }
                    return mainSleep.contains(sample.sampledAt)
                }, by: referenceDay)
                selected = nights.keys.filter { $0 <= today }.max().flatMap { nights[$0] } ?? []
            }
            let last = selected.max(by: MetricSample.earlier)
            let freshness = Freshness.classify(last, at: metric == .restingHeartRate ? morningTime : now,
                                                calendar: calendar, sleepSchedule: profile.sleepSchedule)
            let influence = metric == .restingHeartRate
                ? last.map { Freshness.dailyWeight($0, at: morningTime, calendar: calendar) } ?? 0
                : (freshness == .overnight ? 1.0 : 0.0)
            return makeEvidence(selected, metric: metric, dimension: dimension, baseline: baseline,
                                referenceDay: last.map(referenceDay), freshness: freshness, influence: influence) { z, value, entry, windows in
                response(metric: metric, z: z, value: value, entry: entry, windows: windows, profile: profile,
                         lowOxygenSlots: metric == .oxygenPercent ? Set(selected.filter { $0.value < 92 }
                            .map { hrvWindow(containing: $0.sampledAt) }).count : 0)
            }
        }

        let sleep = [(overnight(.sleepMinutes, .sleep), 0.75), (overnight(.awakeMinutes, .sleep), 0.25)]
        let rmssd = overnight(.hrvRMSSD, .nightVitals)
        let sdnn = overnight(.hrvSDNN, .nightVitals)
        let nightHRV = rmssd.influence > 0 || (rmssd.sampledAt != nil && sdnn.sampledAt == nil) ? rmssd : sdnn
        let night = [(nightHRV, 0.55), (overnight(.heartRate, .nightVitals), 0.285),
                     (overnight(.restingHeartRate, .nightVitals), 0.165)]
        let gates = [Metric.respiratoryRate, .wristTemperature, .oxygenPercent].map { overnight($0, .nightVitals) }
        let active = gates.filter { $0.impact == .marked }
        let secondSeverity = active.map(\.gateSeverity).sorted(by: >).dropFirst().first ?? 0
        let concurrentLoss = 8 * smoothstep(secondSeverity)
        let gate = VitalitySnapshot.NightGate(activeMetrics: active.map(\.metric),
                                              loss: gates.reduce(concurrentLoss) { $0 + $1.penalty },
                                              concurrentLoss: concurrentLoss)

        let sleepMean = morningMean(sleep)
        let nightMean = morningMean(night)
        let nightScore = nightMean.map { clamp($0 - gate.loss, to: 0...100) }
        var subscores: [Dimension: Double] = [:]
        subscores[.sleep] = sleepMean
        subscores[.nightVitals] = nightScore

        func daytime(_ metric: Metric, seconds: TimeInterval) -> MetricEvidence {
            let samples = groups[metric, default: []].filter {
                $0.period == .daytime && (mainSleep?.contains($0.sampledAt) != true)
            }
            let latest = samples.max(by: MetricSample.earlier)
            let selected = latest.map { last in samples.filter { last.sampledAt.timeIntervalSince($0.sampledAt) <= seconds } } ?? []
            let reference = selected.map(referenceDay).min()
            let age = latest.map { now.timeIntervalSince($0.sampledAt) }
            return makeEvidence(selected, metric: metric, dimension: .daytime, baseline: baseline,
                                referenceDay: reference, freshness: age.map(Freshness.daytimeLevel) ?? .missing,
                                influence: age.map(Freshness.daytimeWeight) ?? 0) { z, _, _, _ in
                if metric.isHRV {
                    return (10 * smoothstep((z - 0.5) / 2) - 10 * smoothstep((-z - 0.5) / 2), 0, nil)
                }
                let bonus = 5 * smoothstep((-z - 0.5) / 1.5) * (1 - smoothstep(-z - 2))
                return (bonus - 8 * smoothstep((z - 0.5) / 2), 0, nil)
            }
        }

        let dayRMSSD = daytime(.hrvRMSSD, seconds: 3600)
        let daySDNN = daytime(.hrvSDNN, seconds: 3600)
        let substituteShare = 1 - min(1, dayRMSSD.influence / 0.6)
        var dayHRV: [MetricEvidence] = []
        if dayRMSSD.influence > 0 { dayHRV.append(dayRMSSD) }
        if daySDNN.influence > 0 && substituteShare > 0 {
            dayHRV.append(daySDNN.withInfluence(daySDNN.influence * substituteShare))
        }
        if dayHRV.isEmpty {
            dayHRV = [dayRMSSD.sampledAt != nil ? dayRMSSD : daySDNN]
        }

        let pulse = daytime(.heartRate, seconds: 7200)
        let check = input.quickCheck.flatMap {
            $0.sampledAt <= now && mainSleep?.contains($0.sampledAt) != true ? $0 : nil
        }
        let currentPulse: MetricEvidence
        if let check, check.sampledAt >= (pulse.sampledAt ?? .distantPast),
           now.timeIntervalSince(check.sampledAt) < 14400 {
            let sample = MetricSample(.heartRate, check.meanBPM, at: check.sampledAt)
            let age = now.timeIntervalSince(check.sampledAt)
            currentPulse = makeEvidence([sample], metric: .heartRate, dimension: .daytime, baseline: baseline,
                                        referenceDay: referenceDay(sample), freshness: Freshness.daytimeLevel(age: age),
                                        influence: Freshness.daytimeWeight(age: age), source: .quickCheck) { z, _, _, _ in
                let q = smoothstep((-check.changeBPM - 1) / 5) * (1 - smoothstep((check.standardDeviationBPM - 3) / 5))
                let reward = 6 * q * (1 - smoothstep((z - 0.5) / 1.5))
                let loss = 7 * smoothstep((z - 0.5) / 2) * (1 - 0.5 * q)
                return (reward - loss, 0, nil)
            }
        } else {
            currentPulse = pulse
        }

        let nap = input.nap.flatMap { value -> NapSummary? in
            guard value.interval.end <= now, value.interval.end >= wake,
                  mainSleep?.intersects(value.interval) != true else { return nil }
            return value
        }
        let napWeight = nap.map { Freshness.daytimeWeight(age: now.timeIntervalSince($0.interval.end)) } ?? 0
        let napPoints = nap.map { 4 * smoothstep((min($0.asleepMinutes, 40) - 10) / 30) * napWeight } ?? 0
        let daytimeEvidence = dayHRV + [currentPulse]
        let hasDaytime = napWeight > 0 || daytimeEvidence.contains { $0.influence > 0 }
        let rawDelta = daytimeEvidence.reduce(napPoints) { $0 + $1.scoreChange * $1.influence }
        let delta = limitIntraday(rawDelta, nightGateActive: gate.isActive)

        let base: Double?
        let source: VitalitySnapshot.MorningSource?
        switch (nightScore, sleepMean) {
        case let (night?, sleep?):
            base = 0.60 * night + 0.40 * sleep
            source = .sleepAndNightVitals
        case let (night?, nil):
            base = night
            source = .nightVitals
        case let (nil, sleep?):
            base = clamp(sleep - 0.60 * gate.loss, to: 0...100)
            source = .sleep
        case (nil, nil) where hasDaytime:
            base = clamp(80 - 0.60 * gate.loss, to: 0...100)
            source = .intradayOnly
        default:
            base = nil
            source = nil
        }

        let evidence = sleep.map(\.0) + night.map(\.0) + gates + daytimeEvidence
        let drivers = morningDrivers(sleep, share: nightScore == nil ? 1 : 0.40)
            + morningDrivers(night, share: sleepMean == nil ? 1 : 0.60)
            + gates.map { ($0, -$0.penalty * (nightScore != nil && sleepMean == nil ? 1 : 0.60)) }
            + daytimeEvidence.map { ($0, $0.scoreChange * $0.influence) }
        let keyDrivers = drivers.filter { $0.1 != 0 }.sorted { abs($0.1) > abs($1.1) }.prefix(3).map(\.0)
        return VitalitySnapshot(assessedAt: now, morningBase: base, morningSource: source, nightGate: gate,
                                rawIntradayDelta: rawDelta, intradayDelta: delta, hasIntradayEvidence: hasDaytime,
                                intradayPositiveCapped: rawDelta > delta && rawDelta > 0, napPoints: napPoints,
                                score: base.map { Int(clamp(($0 + delta).rounded(), to: 0...100)) },
                                subscores: subscores, evidence: evidence, keyDrivers: keyDrivers,
                                feeling: input.feeling, context: input.context,
                                quickCheck: currentPulse.source == .quickCheck ? check : nil)
    }

    static func limitIntraday(_ points: Double, nightGateActive: Bool) -> Double {
        clamp(points, to: -20...(nightGateActive ? 6 : 15))
    }

    private static func morningMean(_ items: [(MetricEvidence, Double)]) -> Double? {
        let total = items.reduce(0) { $0 + $1.0.influence * $1.1 }
        guard total > 0 else { return nil }
        let change = items.reduce(0) { $0 + $1.0.scoreChange * $1.0.influence * $1.1 }
        return anchor + change / total
    }

    private static func morningDrivers(_ items: [(MetricEvidence, Double)], share: Double) -> [(MetricEvidence, Double)] {
        let total = items.reduce(0) { $0 + $1.0.influence * $1.1 }
        guard total > 0 else { return [] }
        return items.map { ($0.0, $0.0.scoreChange * $0.0.influence * $0.1 * share / total) }
    }

    private static func makeEvidence(_ samples: [MetricSample], metric: Metric, dimension: Dimension,
                                     baseline: PersonalBaseline, referenceDay: Date?, freshness: Freshness,
                                     influence: Double, source: MetricEvidence.Source = .samples,
                                     response: (Double, Double, PersonalBaseline.Entry, Int) -> (Double, Double, MetricEvidence.Impact?)) -> MetricEvidence {
        let period: SamplePeriod = dimension == .daytime || metric == .restingHeartRate ? .daytime : .night
        let last = samples.max(by: MetricSample.earlier)
        let entry = baseline.entry(for: metric, period: period, referenceDay: referenceDay)
        let summary = modeledSummary(samples)
        let value = summary.map { metric.physical($0.value) }
        let z = value.flatMap { baseline.deviation(for: metric, value: $0, period: period, referenceDay: referenceDay) }
        let weight = z == nil ? 0 : influence
        var points = 0.0, severity = 0.0
        var impact = MetricEvidence.Impact.unavailable
        if let value, let z, weight > 0 {
            let (change, gateSeverity, specifiedImpact) = response(z, value, entry, summary?.windows ?? 0)
            points = change
            severity = gateSeverity
            impact = specifiedImpact ?? (change > 0 ? .favorable : change < 0 ? (abs(z) >= 2 ? .marked : .mild) : .neutral)
        }
        return .init(source: source, windowStart: samples.map(\.sampledAt).min(), metric: metric, dimension: dimension,
                     sampledAt: last?.sampledAt, freshness: freshness, value: value, sampleCount: samples.count,
                     hrvWindowCount: metric.isHRV ? summary?.windows ?? 0 : 0,
                     estimatedNight: samples.contains(where: \.estimatedNight), deviation: z, baseline: entry,
                     influence: weight, impact: impact, scoreChange: points, gateSeverity: severity)
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    private static func smoothstep(_ value: Double) -> Double {
        let u = clamp(value, to: 0...1)
        return u * u * (3 - 2 * u)
    }

    private static func response(metric: Metric, z: Double, value: Double, entry: PersonalBaseline.Entry,
                                 windows: Int, profile: UserProfile, lowOxygenSlots: Int) -> (Double, Double, MetricEvidence.Impact?) {
        switch metric {
        case .respiratoryRate, .wristTemperature:
            let magnitude = abs(z)
            let loss = (metric == .respiratoryRate ? 30.0 : 32.0) * smoothstep((magnitude - 1) / 2)
            return (-loss, max(0, magnitude - 2), magnitude > 2 ? .marked : loss > 0 ? .mild : .neutral)
        case .oxygenPercent:
            let absolute = lowOxygenSlots >= 3 ? (92 - value) / 2 : 0
            let severity = max(0, -z - 2, absolute)
            let loss = 20 * smoothstep(max(0, -z - 1, absolute) / 2)
            return (-loss, severity, severity > 0 ? .marked : loss > 0 ? .mild : .neutral)
        default:
            break
        }

        var adverse = 0.0, positive = 0.0, bonusWeight = 1.0
        switch metric {
        case .hrvRMSSD, .hrvSDNN:
            adverse = -z - 0.5
            positive = z - 0.5
        case .heartRate, .restingHeartRate:
            adverse = z - 0.5
            positive = -z - 0.5
            bonusWeight = 1 - smoothstep(-z - 2)
        case .sleepMinutes:
            adverse = -z - 0.5
            let range = PopulationReference.sleepBonusRange(for: profile)
            positive = (min(range.upperBound, value) - max(range.lowerBound, entry.center ?? value)) / entry.scale - 0.5
        case .awakeMinutes:
            adverse = z - 0.5
        default:
            break
        }
        let a2 = max(0, adverse) * max(0, adverse)
        let p2 = max(0, positive) * max(0, positive)
        let halfSaturation = metric == .hrvRMSSD ? 0.36 - 0.11 * smoothstep(Double(windows - 5) / 43) : 0.36
        let change = (100 - anchor) * bonusWeight * p2 / (p2 + halfSaturation) - anchor * a2 / (a2 + 4)
        let impact: MetricEvidence.Impact = adverse >= 1.5 ? .marked : adverse > 0 ? .mild
            : change > 0 ? .favorable : abs(z) > 0.5 ? .noBonus : .neutral
        return (change, 0, impact)
    }
}

private extension MetricEvidence {
    func withInfluence(_ weight: Double) -> Self {
        .init(source: source, windowStart: windowStart, metric: metric, dimension: dimension,
              sampledAt: sampledAt, freshness: freshness, value: value, sampleCount: sampleCount,
              hrvWindowCount: hrvWindowCount, estimatedNight: estimatedNight, deviation: deviation, baseline: baseline,
              influence: weight, impact: impact, scoreChange: scoreChange, gateSeverity: gateSeverity)
    }
}
