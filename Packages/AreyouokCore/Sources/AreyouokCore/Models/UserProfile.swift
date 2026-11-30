import Foundation

public enum AgeBand: String, CaseIterable, Codable, Sendable {
    case age18To29, age30To39, age40To49, age50To59, age60To69, age70Plus, unspecified

    public init(age: Int) {
        switch age {
        case 18...29: self = .age18To29
        case 30...39: self = .age30To39
        case 40...49: self = .age40To49
        case 50...59: self = .age50To59
        case 60...69: self = .age60To69
        case 70...: self = .age70Plus
        default: self = .unspecified
        }
    }
}

public enum BiologicalSex: String, CaseIterable, Codable, Sendable {
    case male, female, unspecified
}

public struct SleepSchedule: Codable, Equatable, Sendable {
    public let bedtimeMinutes: Int
    public let wakeMinutes: Int

    public init?(bedtimeMinutes: Int, wakeMinutes: Int) {
        guard (0..<1440).contains(bedtimeMinutes), (0..<1440).contains(wakeMinutes),
              bedtimeMinutes != wakeMinutes else { return nil }
        self.bedtimeMinutes = bedtimeMinutes
        self.wakeMinutes = wakeMinutes
    }

    private enum CodingKeys: String, CodingKey { case bedtimeMinutes, wakeMinutes }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let bedtime = try values.decode(Int.self, forKey: .bedtimeMinutes)
        let wake = try values.decode(Int.self, forKey: .wakeMinutes)
        guard let schedule = Self(bedtimeMinutes: bedtime, wakeMinutes: wake) else {
            throw DecodingError.dataCorruptedError(forKey: .bedtimeMinutes, in: values,
                                                   debugDescription: "Invalid sleep schedule")
        }
        self = schedule
    }

    /// Local minutes since midnight. Split successive nights halfway through the usual awake interval.
    public var nightBoundaryMinutes: Int {
        let awakeMinutes = (bedtimeMinutes - wakeMinutes + 1440) % 1440
        return (wakeMinutes + (awakeMinutes + 1) / 2) % 1440
    }

    /// Group a night sample with the calendar date on which that sleep episode ends.
    public static func nightReferenceDay(for date: Date, in calendar: Calendar, schedule: Self? = nil) -> Date {
        let day = calendar.startOfDay(for: date)
        let offset: Int
        if let schedule {
            let minutes = schedule.nightBoundaryMinutes
            guard let boundary = schedule.time(minutes, on: day, calendar: calendar) else { return day }
            if minutes >= schedule.wakeMinutes {
                offset = date >= boundary ? 1 : 0
            } else {
                offset = date < boundary ? -1 : 0
            }
        } else {
            offset = calendar.component(.hour, from: date) >= 18 ? 1 : 0
        }
        return offset == 0 ? day : calendar.date(byAdding: .day, value: offset, to: day) ?? day
    }

    /// Estimate the sleep interval ending on the supplied local wake day.
    public func estimatedNightWindow(forWakeDay date: Date, in calendar: Calendar) -> DateInterval? {
        let day = calendar.startOfDay(for: date)
        let bedtimeDay = calendar.date(byAdding: .day, value: bedtimeMinutes > wakeMinutes ? -1 : 0, to: day)
        guard let bedtimeDay, let start = time(bedtimeMinutes, on: bedtimeDay, calendar: calendar),
              let end = time(wakeMinutes, on: day, calendar: calendar), start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    private func time(_ minutes: Int, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }
}

public struct UserProfile: Equatable, Sendable {
    public let ageBand: AgeBand
    public let sex: BiologicalSex
    public let sleepSchedule: SleepSchedule?
    public let isOlderAdult: Bool

    public static let `default` = UserProfile()

    public init(ageBand: AgeBand = .unspecified, sex: BiologicalSex = .unspecified,
                sleepSchedule: SleepSchedule? = nil, isOlderAdult: Bool = false) {
        self.ageBand = ageBand
        self.sex = sex
        self.sleepSchedule = sleepSchedule
        self.isOlderAdult = ageBand == .age70Plus || (ageBand == .age60To69 && isOlderAdult)
    }

    public init(age: Int, sex: BiologicalSex = .unspecified, sleepSchedule: SleepSchedule? = nil) {
        self.init(ageBand: AgeBand(age: age), sex: sex, sleepSchedule: sleepSchedule, isOlderAdult: age >= 65)
    }
}
