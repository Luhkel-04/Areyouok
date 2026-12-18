import Foundation
import AreyouokCore

enum MockProfile: String, CaseIterable, Identifiable {
    case restored, tired, stale, partial, coldStart, postWorkout, postActivity, empty
    case pitchDemo

    var id: String { rawValue }
    func title(in language: AppLanguage) -> String {
        switch self {
        case .restored: language.ui("恢复良好")
        case .tired: language.ui("恢复不足")
        case .stale: language.ui("日内样本过期")
        case .partial: language.ui("缺少夜间指标")
        case .coldStart: language.ui("个人历史不足")
        case .postWorkout: language.ui("力量训练后 2 小时")
        case .postActivity: language.ui("活动圆环运动后 90 分钟")
        case .empty: language.ui("没有样本")
        case .pitchDemo: language.ui("路演演示 · 58分")
        }
    }

    func assessmentTime(on date: Date, calendar: Calendar) -> Date {
        guard self == .pitchDemo else { return date }
        // Replay the same pre-lunch instant even when presenting before sunrise.
        return calendar.date(bySettingHour: 11, minute: 30, second: 0, of: date) ?? date
    }
}

enum MockHealthDataSource {
    static func load(_ profile: MockProfile, at now: Date, calendar: Calendar, historyDays: Int = 14) -> HealthData {
        guard profile != .empty else { return HealthData() }
        let today = calendar.startOfDay(for: now)
        var data = HealthData()
        let historyDays = profile == .coldStart ? min(3, historyDays) : historyDays
        let morning = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: today) ?? today
        let postExercise = profile == .postWorkout || profile == .postActivity
        let lastWake = min(morning, postExercise ? now.addingTimeInterval(-4 * 3600) : now)
        for offset in (-historyDays)...0 {
            guard let wake = calendar.date(byAdding: .day, value: offset, to: lastWake),
                  let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let variation = Double(abs(offset) % 4)
            if profile == .pitchDemo && offset == 0 {
                appendPitchMorning(to: &data, wake: morning, now: now)
                continue
            }
            if profile == .pitchDemo && offset.isMultiple(of: 2),
               let workout = WorkoutRecord(interval: DateInterval(start: wake.addingTimeInterval(3 * 3600), duration: 1800),
                                           category: .cardio, effortScore: 5) {
                data.workouts.append(workout)
            }
            let tired = offset == 0 && profile == .tired
            let minutes = tired ? 305 : 450 - variation * 9
            let awake = tired ? 50 : 20 + variation
            let episode = SleepEpisode(
                interval: DateInterval(start: wake.addingTimeInterval(-(minutes + awake) * 60), end: wake),
                asleepMinutes: minutes, awakeMinutes: awake,
                stages: SleepStages(coreMinutes: minutes * 0.53, deepMinutes: minutes * 0.19, remMinutes: minutes * 0.23)
            )
            data.sleep.append(episode)
            data.samples += episode.samples
            let night = wake.addingTimeInterval(-45 * 60)
            if profile != .partial || offset != 0 {
                data.samples += [
                    MetricSample(.heartRate, (tired ? 77 : 59) + variation, at: night, period: .night, referenceDate: wake),
                    MetricSample(.hrvSDNN, (tired ? 25 : 47) + variation, at: night, period: .night, referenceDate: wake),
                    MetricSample(.restingHeartRate, (tired ? 82 : 62) + variation, at: min(day.addingTimeInterval(8 * 3600), now)),
                    MetricSample(.respiratoryRate, (tired ? 19 : 15.5) + variation / 5, at: night, period: .night, referenceDate: wake),
                    MetricSample(.oxygenPercent, (tired ? 95 : 97.5) + variation / 10, at: night, period: .night, referenceDate: wake),
                    MetricSample(.wristTemperature, (tired ? 36.9 : 36.2) + variation / 25, at: night, period: .night, referenceDate: wake)
                ]
                if offset != 0 || profile != .tired {
                    for index in 0..<4 {
                        let value = (offset == 0 && profile == .restored ? 54.0 : 40.0) + variation + Double(index)
                        data.samples.append(MetricSample(.hrvRMSSD, value, at: night.addingTimeInterval(Double(-index * 600)),
                                                         period: .night, referenceDate: wake))
                    }
                }
            }
            let daytime = offset == 0
                ? now.addingTimeInterval(profile == .stale ? -7 * 3600 : -120)
                : day.addingTimeInterval(14 * 3600)
            let afterWorkout = offset == 0 && postExercise
            let pulse = afterWorkout ? 78.5 : (tired ? 97 : 74) + variation * 3
            let sdnn = afterWorkout ? 48 : (tired ? 28 : 45) + variation * 2
            let rmssd = afterWorkout ? 39.5 : (tired ? 23 : offset == 0 && profile == .restored ? 56 : 38) + variation
            for index in 0..<6 {
                let date = daytime.addingTimeInterval(Double(-index * 300))
                guard date > wake else { continue }
                let jitter = Double(index % 3 - 1)
                data.samples += [
                    MetricSample(.heartRate, pulse + jitter, at: date),
                    MetricSample(.hrvSDNN, sdnn + jitter, at: date),
                    MetricSample(.hrvRMSSD, rmssd + jitter, at: date)
                ]
            }
        }
        if profile == .postWorkout {
            for daysAgo in [0, 3, 6, 9, 12, 15, 18] {
                guard let end = calendar.date(byAdding: .day, value: -daysAgo, to: now.addingTimeInterval(-2 * 3600))
                else { continue }
                let span = DateInterval(start: end.addingTimeInterval(daysAgo == 0 ? -75 * 60 : -40 * 60), end: end)
                if let workout = WorkoutRecord(interval: span, category: .strength, averageHeartRate: 112,
                                               effortScore: daysAgo == 0 ? 9 : 6) {
                    data.workouts.append(workout)
                }
            }
        }
        if profile == .postActivity {
            let end = now.addingTimeInterval(-90 * 60)
            let first = DateInterval(start: end.addingTimeInterval(-3600), duration: 1800)
            let second = DateInterval(start: first.end, end: end)
            data.activityBuckets = [
                ActivityBucket(interval: first, activeEnergyKcal: 210, exerciseMinutes: 17),
                ActivityBucket(interval: second, activeEnergyKcal: 210, exerciseMinutes: 18)
            ].compactMap { $0 }
            data.dailyBasalEnergyKcal = 1540
        }
        // Low-intensity movement supplies daily kcal in the preview without triggering a workout.
        let recorded = data.activityBuckets.map(\.interval)
        for offset in (-historyDays)...0 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            for hour in 8..<21 {
                guard let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), start < now else { continue }
                let interval = DateInterval(start: start, end: min(start.addingTimeInterval(1800), now))
                let kcal = Double(8 + (hour + abs(offset)) % 9) * interval.duration / 1800
                if !recorded.contains(where: { ($0.intersection(with: interval)?.duration ?? 0) > 0 }),
                   let bucket = ActivityBucket(interval: interval, activeEnergyKcal: kcal, exerciseMinutes: 0) {
                    data.activityBuckets.append(bucket)
                }
            }
        }
        return data
    }

    private static func appendPitchMorning(to data: inout HealthData, wake: Date, now: Date) {
        let sleep = SleepEpisode(interval: DateInterval(start: wake.addingTimeInterval(-350 * 60), end: wake),
                                 asleepMinutes: 330, awakeMinutes: 20,
                                 stages: SleepStages(coreMinutes: 190, deepMinutes: 65, remMinutes: 75))
        data.sleep.append(sleep)
        data.samples += sleep.samples
        let night = wake.addingTimeInterval(-45 * 60)
        data.samples += [
            MetricSample(.heartRate, 64, at: night, period: .night, referenceDate: wake),
            MetricSample(.restingHeartRate, 67, at: wake),
            MetricSample(.respiratoryRate, 15.8, at: night, period: .night, referenceDate: wake),
            MetricSample(.oxygenPercent, 97.6, at: night, period: .night, referenceDate: wake),
            MetricSample(.wristTemperature, 36.25, at: night, period: .night, referenceDate: wake)
        ]
        for window in 0..<4 {
            let time = night.addingTimeInterval(Double(-window * 600))
            data.samples.append(MetricSample(.hrvRMSSD, 32, at: time, period: .night, referenceDate: wake))
            data.samples.append(MetricSample(.hrvSDNN, 40, at: time, period: .night, referenceDate: wake))
        }
        for window in 0..<6 {
            let time = now.addingTimeInterval(Double(-120 - window * 300))
            data.samples += [MetricSample(.heartRate, 78, at: time), MetricSample(.hrvRMSSD, 39, at: time),
                             MetricSample(.hrvSDNN, 48, at: time)]
        }
        let end = now.addingTimeInterval(-90 * 60)
        if let workout = WorkoutRecord(interval: DateInterval(start: end.addingTimeInterval(-34 * 60), end: end),
                                       category: .cardio, effortScore: 9) {
            data.workouts.append(workout)
        }
    }

    static func readCurveSeries(for item: MetricCurveItem, granularity: MetricCurveGranularity, profile: MockProfile,
                                at now: Date, calendar: Calendar) async -> [MetricSeriesPoint] {
        let series = MetricSeriesAggregator(for: item, granularity: granularity, at: now, calendar: calendar)
        guard let start = series.bucketStarts.first, profile != .empty else { return [] }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: now)).day ?? 0
        let data = load(profile, at: now, calendar: calendar, historyDays: days + 1)
        if item == .activeEnergy {
            // A workout fixture can straddle the hour. Apportion that half-hour by its actual overlap.
            var energy: [MetricSeriesPoint] = []
            for bucket in data.activityBuckets {
                var cursor = bucket.interval.start
                while cursor < bucket.interval.end, let hour = calendar.dateInterval(of: .hour, for: cursor) {
                    let end = min(hour.end, bucket.interval.end)
                    let share = end.timeIntervalSince(cursor) / bucket.interval.duration
                    energy.append(.init(date: cursor, value: bucket.activeEnergyKcal * share))
                    cursor = end
                }
            }
            return series.aggregate(energy)
        }
        var samples = data.samples.filter { item.metrics.contains($0.metric) && (item == .restingHeartRate || $0.period == item.period) }
        if item.granularities.contains(.hourly) {
            let byDay = Dictionary(grouping: samples) { calendar.startOfDay(for: $0.referenceDate ?? $0.sampledAt) }
            for episode in data.sleep {
                let day = calendar.startOfDay(for: episode.interval.end)
                guard let originals = byDay[day] else { continue }
                for metric in item.metrics {
                    guard let latest = originals.filter({ $0.metric == metric }).max(by: { $0.sampledAt < $1.sampledAt })
                    else { continue }
                    var date = (item.period == .night ? episode.interval.start : episode.interval.end).addingTimeInterval(1800)
                    while date < latest.sampledAt.addingTimeInterval(-1800) {
                        let hour = Double(calendar.component(.hour, from: date))
                        let value = latest.value * (1 + 0.014 * sin(hour))
                        samples.append(.init(metric, value, at: date, period: item.period, referenceDate: latest.referenceDate))
                        date = date.addingTimeInterval(3600)
                    }
                }
            }
        }
        return series.aggregate(series.samplePoints(samples))
    }
}
