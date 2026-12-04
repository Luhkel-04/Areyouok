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
    public let windowCount: Int
    public var hrvWindowCount: Int { metric.isHRV ? windowCount : 0 }
    public let estimatedNight: Bool
    public let deviation: Double?
    public let baseline: PersonalBaseline.Entry
    public var baselineDays: Int { baseline.days }
    public let influence: Double  // Freshness, including any HRV fallback share.
    public let impact: Impact
    public let scoreChange: Double
    public let isSpikeSuppressed: Bool
    public var penalty: Double { max(0, -scoreChange) }
    fileprivate let gateSeverity: Double
}

public struct VitalitySnapshot: Sendable {
    public struct NightGate: Sendable {
        public let activeMetrics: [Metric]
        public let loss: Double
        public let concurrentLoss: Double
        public var isActive: Bool { activeMetrics.count >= 2 }
    }

    public let assessedAt: Date
    public let nightGate: NightGate
    public var hasIntradayEvidence: Bool { subscores[.daytime] != nil }
    public let napPoints: Double
    public let workoutLoad: WorkoutLoadSnapshot?
    public let workoutEvidenceAt: Date?
    public let isLowConfidence: Bool
    public let score: Int?
    public var level: VitalityLevel? { score.map(VitalityLevel.init) }
    public let subscores: [Dimension: Double]
    public let effectiveWeights: [Dimension: Double]
    public let evidence: [MetricEvidence]
    public let keyDrivers: [MetricEvidence]
    public let feeling: Feeling
    public let context: ActivityContext
    public let quickCheck: QuickCheckSummary?

    var contributingEvidence: [MetricEvidence] {
        evidence.filter { $0.influence > 0 && effectiveWeights[$0.dimension, default: 0] > 0 }
    }

    public func presentationValue(for dimension: Dimension) -> Double? {
        subscores[dimension]
    }

    public var suggestsBreathingCheck: Bool {
        guard let latest = evidence.filter({ $0.metric.isHRV }).compactMap(\.sampledAt).max() else { return true }
        return assessedAt.timeIntervalSince(latest) > 7200
    }
}

public enum LocalVitalityEngine {
    public static let steadyStateScore = 75.0
    private static let anchor = steadyStateScore

    private struct DayWindow {
        let at: Date
        let deviation: Double
    }

    private struct DaySignal {
        let evidence: MetricEvidence
        let windows: [DayWindow]
        let direction: Double
    }

    private struct DayAssessment {
        let score: Double
        let scoreWithoutWorkout: Double
        let direction: Double
        let confidence: Double
        let sensorNapConfidence: Double
        let napPoints: Double
        let signals: [MetricEvidence]
        let pulse: MetricEvidence
        let quickCheck: QuickCheckSummary?
    }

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
        let recordedWake = mainSleep?.end ?? sleepEnd
        let wake = recordedWake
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
        let night = [(nightHRV, 0.48), (overnight(.heartRate, .nightVitals), 0.22),
                     (overnight(.restingHeartRate, .nightVitals), 0.12)]
        let gateEvidence = [(overnight(.respiratoryRate, .nightVitals), 0.07),
                            (overnight(.wristTemperature, .nightVitals), 0.07),
                            (overnight(.oxygenPercent, .nightVitals), 0.04)]
        let gates = gateEvidence.map(\.0)
        let active = gates.filter { $0.impact == .marked }
        let secondSeverity = active.map(\.gateSeverity).sorted(by: >).dropFirst().first ?? 0
        let concurrentLoss = 8 * smoothstep(secondSeverity)
        let gate = VitalitySnapshot.NightGate(activeMetrics: active.map(\.metric),
                                              loss: gates.reduce(concurrentLoss) { $0 + $1.penalty },
                                              concurrentLoss: concurrentLoss)

        let nap = input.nap.flatMap { value -> NapSummary? in
            guard value.interval.end <= now, value.interval.end >= wake,
                  mainSleep?.intersects(value.interval) != true else { return nil }
            return value
        }
        let workout = WorkoutLoadEngine.assess(
            input, baseline: baseline, profile: profile, at: now, calendar: calendar
        )
        let day = daytime(groups, check: input.quickCheck, nap: nap, workout: workout, after: recordedWake,
                          at: now, baseline: baseline, referenceDay: referenceDay)
        let sleepScore = dimensionMean(sleep)
        let gateWeight = gateEvidence.reduce(0) { $0 + $1.0.influence * $1.1 }
        let nightConfidenceFromDrivers = night.map { $0.0.influence }.max() ?? 0
        // Gate metrics reserve a neutral share and apply their losses separately.
        let nightMean = nightConfidenceFromDrivers > 0 ? dimensionMean(night, neutralWeight: gateWeight) : nil
        let gateOnly = nightMean == nil && gate.loss > 0 && (sleepScore != nil || day.confidence > 0)
        let nightScore = (nightMean ?? (gateOnly ? anchor : nil)).map { clamp($0 - gate.loss, to: 0...100) }
        let nightConfidence = gateOnly ? 0.5 * (gates.filter { $0.penalty > 0 }.map(\.influence).max() ?? 0)
            : nightConfidenceFromDrivers
        let sleepConfidence = sleep.map { $0.0.influence }.max() ?? 0
        let overnight = weightedMean([(nightScore, 0.60 * nightConfidence), (sleepScore, 0.40 * sleepConfidence)])
        let dayLimit = min(anchor, overnight ?? anchor)
        func adjustedDayScore(_ score: Double) -> Double {
            gate.isActive ? dayLimit * min(anchor, score) / anchor : score
        }
        let dayScore = adjustedDayScore(day.score)
        let sensorSalience = gate.isActive && day.direction >= 0 ? 0 : smoothstep((abs(day.direction) - 0.60) / 0.65)
        let workoutSalience = smoothstep(((workout?.rawPenalty ?? 0) - 4) / 24)
            * smoothstep((anchor - day.score) / 8)
        let salience = max(sensorSalience, workoutSalience)
        let dayTarget = 0.20 + 0.15 * salience

        var subscores: [Dimension: Double] = [:]
        subscores[.sleep] = sleepScore
        subscores[.nightVitals] = nightScore
        if day.confidence > 0 { subscores[.daytime] = dayScore }
        let weightedConfidence: [Dimension: Double] = [
            .nightVitals: 0.60 * (1 - dayTarget) * nightConfidence,
            .sleep: 0.40 * (1 - dayTarget) * sleepConfidence,
            .daytime: dayTarget * day.confidence
        ]
        let contributing = Dimension.allCases.filter { subscores[$0] != nil && weightedConfidence[$0, default: 0] > 0 }
        let denominator = contributing.reduce(0) { $0 + weightedConfidence[$1, default: 0] }
        let weights = Dictionary(uniqueKeysWithValues: Dimension.allCases.map { dimension in
            let weight = subscores[dimension] == nil || denominator == 0 ? 0 : weightedConfidence[dimension, default: 0] / denominator
            return (dimension, weight)
        })
        let score = denominator > 0 ? contributing.reduce(0) { $0 + subscores[$1, default: 0] * weights[$1, default: 0] } : nil

        let dayEvidence = day.signals + [day.pulse]
        let evidence = sleep.map(\.0) + night.map(\.0) + gates + dayEvidence
        let drivers = dimensionDrivers(sleep, share: weights[.sleep, default: 0])
            + dimensionDrivers(night, share: weights[.nightVitals, default: 0], neutralWeight: gateWeight)
            + gates.map { ($0, -$0.penalty * weights[.nightVitals, default: 0]) }
            + dayEvidence.map { item in
                let withheld = gate.isActive && item.scoreChange > 0 && day.score >= anchor
                return (item, withheld ? 0 : item.scoreChange * item.influence * weights[.daytime, default: 0])
            }
        let keyDrivers = drivers.filter { $0.1 != 0 }.sorted { abs($0.1) > abs($1.1) }.prefix(3).map(\.0)
        let napPoints = dayScore - adjustedDayScore(day.score - day.napPoints)
        var workoutLoad = workout?.snapshot
        let workoutPenalty = clamp(adjustedDayScore(day.scoreWithoutWorkout) - dayScore,
                                   to: 0...WorkoutLoadEngine.maximumPenalty)
        workoutLoad?.daytimePenalty = workoutPenalty
        let workoutEvidenceAt = day.confidence > day.sensorNapConfidence || workoutPenalty > 0 ? workout?.evidenceAt : nil
        return VitalitySnapshot(assessedAt: now, nightGate: gate, napPoints: napPoints,
                                workoutLoad: workoutLoad, workoutEvidenceAt: workoutEvidenceAt,
                                isLowConfidence: gateOnly || (overnight == nil && day.confidence > 0),
                                score: score.map { Int(clamp($0.rounded(), to: 0...100)) },
                                subscores: subscores, effectiveWeights: weights, evidence: evidence, keyDrivers: keyDrivers,
                                feeling: input.feeling, context: input.context,
                                quickCheck: day.quickCheck)
    }

    private static func weightedMean(_ values: [(Double?, Double)]) -> Double? {
        let present = values.compactMap { value, weight in value.map { ($0, weight) } }
        let sum = present.reduce(0) { $0 + $1.1 }
        guard sum > 0 else { return nil }
        return present.reduce(0) { $0 + $1.0 * $1.1 } / sum
    }

    private static func dimensionMean(_ items: [(MetricEvidence, Double)], neutralWeight: Double = 0) -> Double? {
        weightedMean(items.map { item, weight in (anchor + item.scoreChange, item.influence * weight) }
            + [(anchor, neutralWeight)])
    }

    private static func dimensionDrivers(_ items: [(MetricEvidence, Double)], share: Double,
                                         neutralWeight: Double = 0) -> [(MetricEvidence, Double)] {
        let total = items.reduce(neutralWeight) { $0 + $1.0.influence * $1.1 }
        guard total > 0 else { return [] }
        return items.map { ($0.0, $0.0.scoreChange * $0.0.influence * $0.1 * share / total) }
    }

    private static func daytime(_ groups: [Metric: [MetricSample]], check: QuickCheckSummary?, nap: NapSummary?,
                                workout: WorkoutLoadEngine.Assessment?,
                                after wake: Date?, at now: Date, baseline: PersonalBaseline,
                                referenceDay: (MetricSample) -> Date) -> DayAssessment {
        func afterWake(_ date: Date) -> Bool {
            wake.map { date > $0 } ?? true
        }
        func passive(_ metric: Metric) -> DaySignal {
            let samples = groups[metric, default: []].filter { $0.period == .daytime && afterWake($0.sampledAt) }
            let latest = samples.map(\.sampledAt).max()
            let selected = latest.map { end in samples.filter { end.timeIntervalSince($0.sampledAt) <= 1800 } } ?? []
            let reference = selected.map(referenceDay).min()
            let entry = baseline.entry(for: metric, referenceDay: reference)
            let slots = fiveMinuteWindows(selected)
            var weightedZ = 0.0, weightedValue = 0.0, weightSum = 0.0
            let windows = slots.compactMap { slot -> DayWindow? in
                guard let latest, let center = entry.center else { return nil }
                let z = clamp((slot.value - metric.modeled(center)) / entry.scale, to: -3...3)
                let weight = exp2(-latest.timeIntervalSince(slot.at) / 600)
                weightedZ += z * weight
                weightedValue += slot.value * weight
                weightSum += weight
                return DayWindow(at: slot.at, deviation: metric.isHRV ? z : pulseDirection(z))
            }
            let z = weightSum > 0 ? weightedZ / weightSum : nil
            let value = weightSum > 0 ? metric.physical(weightedValue / weightSum) : nil
            let evidence = dayEvidence(metric, samples: selected, entry: entry, at: now, z: z, value: value, count: slots.count)
            let direction = z.map { metric.isHRV ? $0 : pulseDirection($0) } ?? 0
            return DaySignal(evidence: evidence, windows: windows, direction: direction)
        }

        let rmssd = passive(.hrvRMSSD)
        let sdnn = passive(.hrvSDNN)
        let passivePulse = passive(.heartRate)
        let pickedCheck = check.flatMap { candidate in
            afterWake(candidate.sampledAt) && candidate.sampledAt >= (passivePulse.evidence.sampledAt ?? .distantPast)
                && Freshness.daytimeWeight(age: now.timeIntervalSince(candidate.sampledAt)) > 0 ? candidate : nil
        }
        let pulse: DaySignal
        if let check = pickedCheck {
            let sample = MetricSample(.heartRate, check.meanBPM, at: check.sampledAt)
            let reference = referenceDay(sample)
            let entry = baseline.entry(for: .heartRate, referenceDay: reference)
            let z = baseline.deviation(for: .heartRate, value: check.meanBPM, referenceDay: reference)
            let q = smoothstep((-check.changeBPM - 1) / 5) * (1 - smoothstep((check.standardDeviationBPM - 3) / 5))
            let p = z ?? 0
            let reward = 1.5 * q * (1 - smoothstep((p - 0.28) / 1.72))
            let loss = max(p, 0) * (1 - 0.5 * q)
            let direction = clamp(reward - loss, to: -3...3)
            let evidence = dayEvidence(.heartRate, samples: [sample], entry: entry, at: now,
                                       z: z, value: check.meanBPM, count: 0, source: .quickCheck)
            pulse = DaySignal(evidence: evidence, windows: [DayWindow(at: check.sampledAt, deviation: direction)],
                              direction: direction)
        } else {
            pulse = passivePulse
        }

        let fR = rmssd.evidence.influence
        let fS = sdnn.evidence.influence * (1 - min(1, fR / 0.6))
        let hrvSignals = [(rmssd, fR), (sdnn, fS)].filter { $0.1 > 0 }
        let pulseFreshness = pulse.evidence.influence
        let confirmedHRV = hrvSignals.map { item, weight in
            (item, weight, confirmedDirection(item, corroboratedBy: [(pulse, pulseFreshness)]))
        }
        let confirmedPulse = confirmedDirection(pulse, corroboratedBy: hrvSignals)
        let hrvConfidence = fR + fS
        let sensorConfidence = max(hrvConfidence, pulseFreshness)
        let sensorInputs: [(Double?, Double)] = confirmedHRV.map { ($0.2, 0.60 * $0.1) }
            + [(confirmedPulse, 0.40 * pulseFreshness)]
        let sensorDirection = weightedMean(sensorInputs) ?? 0
        let napFreshness = nap.flatMap { $0.asleepMinutes > 10 ? $0 : nil }
            .map { Freshness.daytimeWeight(age: now.timeIntervalSince($0.interval.end)) } ?? 0
        let sensorNapConfidence = max(sensorConfidence, napFreshness)
        let direction = sensorNapConfidence > 0 ? sensorDirection * sensorConfidence / sensorNapConfidence : 0
        let bonus = nap.map { 8 * smoothstep((min($0.asleepMinutes, 40) - 10) / 30) } ?? 0
        let napPoints = sensorNapConfidence > 0 ? bonus * napFreshness / sensorNapConfidence : 0
        let sensorScore = mappedDayScore(direction)
        let workoutPenalty = workout?.rawPenalty ?? 0
        let sensorPenalty = max(0, anchor - sensorScore)
        let overlap = 0.75 * min(sensorPenalty, workoutPenalty)
        let scoreAfterWorkout = clamp(sensorScore - workoutPenalty + overlap, to: 0...100)
        let total = clamp(scoreAfterWorkout + napPoints, to: 0...100)
        let scoreWithoutWorkout = clamp(sensorScore + napPoints, to: 0...100)

        func scored(_ item: DaySignal, weight: Double, direction: Double) -> MetricEvidence {
            let change = mappedDayScore(direction) - anchor
            let impact: MetricEvidence.Impact = weight == 0 ? .unavailable
                : change > 0 ? .favorable : change < 0 ? (direction <= -1.25 ? .marked : .mild) : .neutral
            return item.evidence.withDayImpact(weight: weight, impact: impact, scoreChange: change,
                                               suppressed: weight > 0 && abs(item.direction - direction) > 1e-9)
        }
        let hrv = confirmedHRV.isEmpty ? [rmssd.evidence.sampledAt != nil ? rmssd.evidence : sdnn.evidence]
            : confirmedHRV.map { scored($0.0, weight: $0.1, direction: $0.2) }
        return DayAssessment(score: total, scoreWithoutWorkout: scoreWithoutWorkout, direction: direction,
                             confidence: max(sensorNapConfidence, workout?.confidence ?? 0),
                             sensorNapConfidence: sensorNapConfidence, napPoints: total - scoreAfterWorkout,
                             signals: hrv, pulse: scored(pulse, weight: pulseFreshness, direction: confirmedPulse),
                             quickCheck: pickedCheck)
    }

    private static func pulseDirection(_ z: Double) -> Double {
        z < 0 ? -z * (1 - smoothstep(-z - 2)) : -z
    }

    private static func mappedDayScore(_ direction: Double) -> Double {
        anchor + 25 * smoothstep((direction - 0.28) / 1.20) - 60 * smoothstep((-direction - 0.28) / 1.60)
    }

    private static func confirmedDirection(_ signal: DaySignal, corroboratedBy others: [(DaySignal, Double)]) -> Double {
        guard signal.evidence.influence > 0 else { return 0 }
        if signal.evidence.source == .quickCheck { return signal.direction }
        let x = signal.direction
        let sign = x < 0 ? -1.0 : 1.0
        let sameDirection = signal.windows.filter { $0.deviation * sign > 0 }
        let second = sameDirection.map { $0.deviation * sign }.sorted(by: >).dropFirst().first ?? 0
        let sustained = smoothstep((second - 0.45) / 0.35)
        let corroboration = others.reduce(0.0) { best, reference in
            guard reference.1 > 0 else { return best }
            return sameDirection.reduce(best) { best, window in
                reference.0.windows.reduce(best) { best, otherWindow in
                    let a = window.deviation * sign
                    let b = otherWindow.deviation * sign
                    guard b > 0, abs(window.at.timeIntervalSince(otherWindow.at)) <= 600 else { return best }
                    let confirmation = smoothstep((max(a, b) - 1.6) / 0.4) * smoothstep((min(a, b) - 0.6) / 0.4)
                    return max(best, confirmation * reference.1)
                }
            }
        }
        let limited = clamp(x, to: -0.5...0.5)
        return limited + max(sustained, corroboration) * (x - limited)
    }

    private static func dayEvidence(_ metric: Metric, samples: [MetricSample], entry: PersonalBaseline.Entry,
                                    at now: Date, z: Double?, value: Double?, count: Int,
                                    source: MetricEvidence.Source = .samples) -> MetricEvidence {
        let last = samples.map(\.sampledAt).max()
        let age = last.map { now.timeIntervalSince($0) }
        return MetricEvidence(source: source, windowStart: samples.map(\.sampledAt).min(), metric: metric, dimension: .daytime,
                              sampledAt: last, freshness: age.map(Freshness.daytimeLevel) ?? .missing,
                              value: value, sampleCount: samples.count, windowCount: count, estimatedNight: false,
                              deviation: z, baseline: entry, influence: z == nil ? 0 : age.map(Freshness.daytimeWeight) ?? 0,
                              impact: .unavailable, scoreChange: 0, isSpikeSuppressed: false, gateSeverity: 0)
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
                     windowCount: summary?.windows ?? 0,
                     estimatedNight: samples.contains(where: \.estimatedNight), deviation: z, baseline: entry,
                     influence: weight, impact: impact, scoreChange: points, isSpikeSuppressed: false, gateSeverity: severity)
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    static func smoothstep(_ value: Double) -> Double {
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
    func withDayImpact(weight: Double, impact: Impact, scoreChange: Double, suppressed: Bool) -> Self {
        .init(source: source, windowStart: windowStart, metric: metric, dimension: dimension,
              sampledAt: sampledAt, freshness: freshness, value: value, sampleCount: sampleCount,
              windowCount: windowCount, estimatedNight: estimatedNight, deviation: deviation, baseline: baseline,
              influence: weight, impact: impact, scoreChange: scoreChange, isSpikeSuppressed: suppressed, gateSeverity: gateSeverity)
    }
}
