import Foundation

enum WorkoutLoadEngine {
    static let maximumPenalty = 32.0
    static let residualWindow: TimeInterval = 24 * 3600
    private static let populationLoad = 45.0
    private static let historyDays = 28

    struct Assessment {
        let snapshot: WorkoutLoadSnapshot
        let rawPenalty: Double
        let confidence: Double
        let evidenceAt: Date?
    }

    static func assess(_ input: AssessmentInput, baseline: PersonalBaseline, profile: UserProfile,
                       at now: Date, calendar: Calendar) -> Assessment? {
        guard !input.workouts.isEmpty || !input.activityBuckets.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -historyDays, to: today),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }

        let restingHR = baseline.entry(for: .restingHeartRate).center
            ?? PopulationReference.spec(for: .restingHeartRate, period: .daytime, profile: .default).center!
        let maxHR = input.workoutAge.map { 208 - 0.7 * Double($0) } ?? 185
        let basalPerMinute = effectiveDailyBasalKcal(measured: input.dailyBasalEnergyKcal, profile: profile) / 1440
        let olderAdult = profile.isOlderAdult || profile.ageBand == .age60To69 || (input.workoutAge ?? 0) >= 60
        let recoveryScale = olderAdult ? 1.2 : 1.0
        let progress = now.timeIntervalSince(today) / tomorrow.timeIntervalSince(today)
        var history: [Date: Double] = [:]
        var todayLoad = 0.0
        var todayCount = 0
        var residual = 0.0
        var recoveryResidual = 0.0
        var latestWorkout: WorkoutRecord?
        var latestImplicit: Date?
        var hasImplicitToday = false
        var latestEvidenceAt: Date?
        var confidence = 0.0

        func accumulate(load: Double, end: Date, day: Date, halfLife: Double, isRecovery: Bool = false) {
            if day >= today {
                todayLoad += load
            } else {
                history[day, default: 0] += load
            }
            let age = now.timeIntervalSince(end)
            guard age < residualWindow else { return }
            let freshness = exp2(-age / (3600 * halfLife * recoveryScale))
            let decayed = load * freshness
            if isRecovery {
                recoveryResidual += decayed
            } else {
                residual += decayed
                if load > 0, latestEvidenceAt.map({ $0 < end }) ?? true {
                    latestEvidenceAt = end
                    confidence = freshness
                }
            }
        }

        let workouts = input.workouts.filter { $0.interval.end <= now && $0.interval.end >= start }
        for workout in workouts {
            let end = workout.interval.end
            if end >= today { todayCount += 1 }
            if end >= today || now.timeIntervalSince(end) < residualWindow,
               latestWorkout.map({ $0.interval.end < end }) ?? true {
                latestWorkout = workout
            }
            accumulate(load: sessionLoad(workout, restingHR: restingHR, maxHR: maxHR, basalPerMinute: basalPerMinute),
                       end: end, day: calendar.startOfDay(for: end), halfLife: halfLife(for: workout.category),
                       isRecovery: workout.category == .recovery)
        }

        if !input.activityBuckets.isEmpty {
            let covered = mergedCoverage(workouts)
            var firstOverlap = 0
            for bucket in input.activityBuckets.sorted(by: { $0.interval.start < $1.interval.start }) {
                let span = bucket.interval
                guard span.end > start, span.end <= now else { continue }
                while firstOverlap < covered.count, covered[firstOverlap].end <= span.start { firstOverlap += 1 }
                var overlap: TimeInterval = 0
                var index = firstOverlap
                while index < covered.count, covered[index].start < span.end {
                    overlap += min(covered[index].end, span.end).timeIntervalSince(max(covered[index].start, span.start))
                    index += 1
                }
                let fraction = max(0, 1 - overlap / span.duration)
                guard fraction > 0,
                      let load = implicitLoad(bucket, fraction: fraction, basalPerMinute: basalPerMinute,
                                              restingHR: restingHR, maxHR: maxHR), load > 0 else { continue }
                // A bucket ending exactly at midnight contains the previous day's activity.
                let endDay = calendar.startOfDay(for: span.end)
                let day = endDay == span.end ? calendar.startOfDay(for: span.start) : endDay
                guard day >= start else { continue }
                hasImplicitToday = hasImplicitToday || day == today
                if day == today || now.timeIntervalSince(span.end) < residualWindow {
                    latestImplicit = max(latestImplicit ?? span.end, span.end)
                }
                accumulate(load: load, end: span.end, day: day, halfLife: 4.5)
            }
        }
        guard latestWorkout != nil || latestImplicit != nil else { return nil }

        // Fade in yesterday and fade out the oldest day to avoid a baseline jump at midnight.
        var activeDays = 0.0
        var historicalLoad = 0.0
        for (day, load) in history.sorted(by: { $0.key < $1.key }) where load >= 12 {
            let weight = day == yesterday ? progress : day == start ? 1 - progress : 1
            activeDays += weight
            historicalLoad += weight * load
        }
        let activeDayMean = activeDays > 0 ? historicalLoad / activeDays : populationLoad
        let baselineShare = min(1, activeDays / 6)
        let baselineLoad = populationLoad + baselineShare * max(0, activeDayMean - populationLoad)

        // Even many recovery activities in a day have a small combined acute contribution.
        residual += min(8, recoveryResidual)
        let ratio = residual / baselineLoad
        let raw = maximumPenalty * LocalVitalityEngine.smoothstep((ratio - 1) / 1.8)
        let snapshot = WorkoutLoadSnapshot(todayLoad: todayLoad, residualLoad: residual, baselineLoad: baselineLoad,
                                           relativeRatio: ratio, level: .init(ratio: ratio), daytimePenalty: 0,
                                           latestWorkoutEndedAt: latestWorkout?.interval.end,
                                           latestWorkoutCategory: latestWorkout?.category, todayWorkoutCount: todayCount,
                                           isBuildingBaseline: activeDays < 6, latestImplicitActivityEndedAt: latestImplicit,
                                           hasImplicitActivityToday: hasImplicitToday ? true : nil)
        return Assessment(snapshot: snapshot, rawPenalty: raw,
                          confidence: confidence * LocalVitalityEngine.smoothstep(raw / 8),
                          evidenceAt: raw > 0 ? latestEvidenceAt : nil)
    }

    static func effectiveDailyBasalKcal(measured: Double?, profile: UserProfile) -> Double {
        if let measured, (900...4000).contains(measured) { return measured }
        let adult: Double
        switch profile.sex {
        case .male: adult = 1700
        case .female: adult = 1380
        case .unspecified: adult = 1540
        }
        switch profile.ageBand {
        case .age60To69: return adult * (profile.isOlderAdult ? 0.90 : 0.94)
        case .age70Plus: return adult * 0.86
        default: return adult
        }
    }

    static func sessionLoad(_ workout: WorkoutRecord, restingHR: Double, maxHR: Double,
                            basalPerMinute: Double = 1540.0 / 1440) -> Double {
        let minutes = workout.activeDuration / 60
        let heartRateIntensity = heartRateReserve(workout.averageHeartRate, restingHR: restingHR, maxHR: maxHR)
            .map(Self.heartRateIntensity)
        let effortIntensity = workout.effortScore.map { effort in 2.2 * (effort / 10) * (effort / 10) }
        let measured: Double?
        if let heartRateIntensity, let effortIntensity {
            measured = 0.75 * heartRateIntensity + 0.25 * effortIntensity
        } else {
            measured = heartRateIntensity ?? effortIntensity
        }

        func fallback(_ prior: Double) -> Double {
            guard let energy = workout.activeEnergyKcal else { return prior }
            return 0.4 * prior + 0.6 * energyIntensity(energy / (minutes * basalPerMinute))
        }

        let intensity: Double
        switch workout.category {
        case .recovery:
            intensity = 0.2 * min(0.35, measured ?? fallback(0.20))
        case .strength:
            intensity = max(heartRateIntensity ?? 0, effortIntensity ?? 0, 0.62,
                            measured == nil ? fallback(0.75) : 0)
        case .hiit:
            intensity = max(heartRateIntensity ?? 0, effortIntensity ?? 0, 0.90,
                            measured == nil ? fallback(1.05) : 0)
        case .cardio:
            intensity = measured ?? fallback(0.70)
        case .mixed:
            intensity = measured ?? fallback(0.58)
        }
        return minutes * intensity
    }

    private static func mergedCoverage(_ workouts: [WorkoutRecord]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for span in workouts.map(\.interval).sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    private static func implicitLoad(_ bucket: ActivityBucket, fraction: Double, basalPerMinute: Double,
                                     restingHR: Double, maxHR: Double) -> Double? {
        let minutes = bucket.interval.duration / 60
        // Energy and minutes shrink together, so their density is unchanged.
        let netMETs = bucket.activeEnergyKcal / (minutes * basalPerMinute)
        // On partial overlap, the bucket's pulse can include the recorded workout.
        let reserve = fraction == 1
            ? heartRateReserve(bucket.averageHeartRate, restingHR: restingHR, maxHR: maxHR) : nil
        guard bucket.exerciseMinutes * fraction >= 3 || netMETs >= 2.8
              || ((reserve ?? 0) >= 0.45 && netMETs >= 1.8) else { return nil }
        let exerciseFloor = 0.8 * bucket.exerciseMinutes / minutes
        let energy = energyIntensity(netMETs)
        let intensity = reserve.map { 0.75 * energy + 0.25 * heartRateIntensity($0) } ?? energy
        return 0.85 * minutes * fraction * max(intensity, exerciseFloor)
    }

    private static func energyIntensity(_ netMETs: Double) -> Double {
        2.35 * LocalVitalityEngine.smoothstep((netMETs - 1) / 7)
    }

    private static func heartRateReserve(_ heartRate: Double?, restingHR: Double, maxHR: Double) -> Double? {
        guard let heartRate, maxHR > restingHR else { return nil }
        return min(1, max(0, (heartRate - restingHR) / (maxHR - restingHR)))
    }

    private static func heartRateIntensity(_ reserve: Double) -> Double {
        let squared = reserve * reserve
        return 0.35 * squared + 2 * squared * squared
    }

    private static func halfLife(for category: WorkoutCategory) -> Double {
        switch category {
        case .recovery: return 2
        case .cardio: return 4
        case .mixed: return 5
        case .hiit: return 6
        case .strength: return 7
        }
    }
}
