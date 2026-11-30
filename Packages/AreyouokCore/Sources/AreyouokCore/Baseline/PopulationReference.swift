public enum PopulationReference {
    public enum SoftGuard: Equatable, Sendable {
        case lower(Double)
        case upper(Double)
    }

    /// Centers and soft boundaries use physical units. HRV scales use the natural-log domain.
    public struct ReferenceSpec: Sendable {
        public let center: Double?
        public let scale: Double
        public let softGuard: SoftGuard?

        fileprivate init(_ center: Double?, _ scale: Double, _ softGuard: SoftGuard? = nil) {
            self.center = center
            self.scale = scale
            self.softGuard = softGuard
        }
    }

    public static func spec(for metric: Metric, period: SamplePeriod, profile: UserProfile) -> ReferenceSpec {
        switch metric {
        case .hrvRMSSD, .hrvSDNN:
            let reference = hrv(for: profile.ageBand)
            if metric == .hrvRMSSD {
                return .init(center(reference.rmssd, sex: profile.sex), 0.36, .lower(reference.rmssdFloor))
            }
            return .init(center(reference.sdnn, sex: profile.sex), 0.30, .lower(reference.sdnnFloor))
        case .sleepMinutes:
            return profile.isOlderAdult ? .init(435, 55, .lower(360)) : .init(450, 60, .lower(390))
        case .awakeMinutes:
            switch profile.ageBand {
            case .age60To69, .age70Plus: return .init(35, 18, .upper(50))
            case .age50To59: return .init(28, 15, .upper(45))
            default: return .init(20, 12, .upper(40))
            }
        case .restingHeartRate:
            let prior = center((63, 67, 65), sex: profile.sex)
            return .init(prior, 8, .upper(prior + 15))
        case .heartRate where period == .night:
            let prior = center((59, 63, 61), sex: profile.sex)
            return .init(prior, 8, .upper(prior + 15))
        case .heartRate:
            return .init(center((73, 77, 75), sex: profile.sex), 15)
        case .respiratoryRate:
            switch profile.ageBand {
            case .age50To59, .age60To69, .age70Plus: return .init(15, 2)
            default: return .init(center((15.2, 15.8, 15.5), sex: profile.sex), 2)
            }
        case .oxygenPercent: return .init(97, 1.5)
        case .wristTemperature: return .init(nil, 0.25)
        }
    }

    public static func sleepBonusRange(for profile: UserProfile) -> ClosedRange<Double> {
        profile.isOlderAdult ? 420...480 : 420...540
    }

    private typealias SexCenters = (male: Double, female: Double, unspecified: Double)

    private static func center(_ centers: SexCenters, sex: BiologicalSex) -> Double {
        switch sex {
        case .male: return centers.male
        case .female: return centers.female
        case .unspecified: return centers.unspecified
        }
    }

    private static func hrv(for age: AgeBand) -> (rmssd: SexCenters, rmssdFloor: Double, sdnn: SexCenters, sdnnFloor: Double) {
        switch age {
        case .age18To29: return ((46, 44, 45), 26, (52, 49, 50), 32)
        case .age30To39: return ((40, 39, 40), 23, (47, 45, 46), 29)
        case .age40To49: return ((34, 34, 34), 19, (42, 41, 42), 26)
        case .age50To59: return ((28, 29, 29), 16, (38, 38, 38), 24)
        case .age60To69: return ((24, 25, 25), 14, (34, 34, 34), 21)
        case .age70Plus: return ((21, 22, 22), 12, (31, 31, 31), 19)
        case .unspecified: return ((40, 40, 40), 20, (45, 45, 45), 26)
        }
    }
}
