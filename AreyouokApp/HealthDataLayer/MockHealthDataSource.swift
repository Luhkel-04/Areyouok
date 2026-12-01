import Foundation
import AreyouokCore

enum MockProfile: String, CaseIterable, Identifiable {
    case restored, tired, stale, partial, coldStart, empty

    var id: String { rawValue }
    var title: String {
        switch self {
        case .restored: "恢复良好"
        case .tired: "恢复不足"
        case .stale: "日内样本过期"
        case .partial: "缺少夜间指标"
        case .coldStart: "个人历史不足"
        case .empty: "没有样本"
        }
    }
}

enum MockHealthDataSource {
    static func load(_ profile: MockProfile, at now: Date, calendar: Calendar) -> HealthData {
        guard profile != .empty else { return HealthData() }
        let today = calendar.startOfDay(for: now)
        var data = HealthData()
        let historyDays = profile == .coldStart ? 3 : 14
        let morning = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: today) ?? today
        let lastWake = min(morning, now)
        for offset in (-historyDays)...0 {
            guard let wake = calendar.date(byAdding: .day, value: offset, to: lastWake),
                  let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let variation = Double(abs(offset) % 4)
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
            for index in 0..<6 {
                let date = daytime.addingTimeInterval(Double(-index * 300))
                guard date > wake else { continue }
                let jitter = Double(index % 3 - 1)
                data.samples += [
                    MetricSample(.heartRate, (tired ? 97 : 74) + variation * 3 + jitter, at: date),
                    MetricSample(.hrvSDNN, (tired ? 28 : 45) + variation * 2 + jitter, at: date),
                    MetricSample(.hrvRMSSD, (tired ? 23 : offset == 0 && profile == .restored ? 56 : 38) + variation + jitter, at: date)
                ]
            }
        }
        return data
    }
}
