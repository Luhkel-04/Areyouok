import Foundation
import HealthKit
import OSLog
import AreyouokCore

@MainActor
final class HealthKitDataSource {
    private let store = HKHealthStore()
    private var observers: [HKObserverQuery] = []

    private struct Quantity: Sendable {
        let metric: Metric
        let type: HKQuantityType
        let unit: HKUnit
        var multiplier = 1.0
    }

    private var quantities: [Quantity] {
        var result = Self.standardQuantities
        if #available(iOS 27.0, watchOS 27.0, *) {
            result.append(.init(metric: .hrvRMSSD, type: HKQuantityType(.heartRateVariabilityRMSSD), unit: .secondUnit(with: .milli)))
        }
        return result
    }

    private static let standardQuantities: [Quantity] = [
        .init(metric: .heartRate, type: HKQuantityType(.heartRate), unit: .count().unitDivided(by: .minute())),
        .init(metric: .restingHeartRate, type: HKQuantityType(.restingHeartRate), unit: .count().unitDivided(by: .minute())),
        .init(metric: .hrvSDNN, type: HKQuantityType(.heartRateVariabilitySDNN), unit: .secondUnit(with: .milli)),
        .init(metric: .respiratoryRate, type: HKQuantityType(.respiratoryRate), unit: .count().unitDivided(by: .minute())),
        .init(metric: .oxygenPercent, type: HKQuantityType(.oxygenSaturation), unit: .percent(), multiplier: 100),
        .init(metric: .wristTemperature, type: HKQuantityType(.appleSleepingWristTemperature), unit: .degreeCelsius())
    ]
    private let sleepType = HKCategoryType(.sleepAnalysis)
    private let heartbeatType = HKSeriesType.heartbeat()
    private let activeEnergyType = HKQuantityType(.activeEnergyBurned)
    private let basalEnergyType = HKQuantityType(.basalEnergyBurned)
    private let exerciseTimeType = HKQuantityType(.appleExerciseTime)
    private static let logger = Logger(subsystem: "Areyouok", category: "HealthKit")

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var workoutTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [HKObjectType.workoutType()]
        if #available(iOS 18.0, watchOS 11.0, *) {
            types.formUnion([HKQuantityType(.workoutEffortScore), HKQuantityType(.estimatedWorkoutEffortScore)])
        }
        return types
    }

    private var readTypes: Set<HKSampleType> {
        workoutTypes.union(Set<HKSampleType>(quantities.map(\.type)))
            .union([sleepType, heartbeatType, activeEnergyType, basalEnergyType, exerciseTimeType])
    }

    private var observedTypes: Set<HKSampleType> {
        #if os(watchOS)
        workoutTypes
        #else
        readTypes
        #endif
    }

    private var authorizationTypes: Set<HKObjectType> {
        var types = Set(readTypes.map { $0 as HKObjectType })
        #if os(iOS)
        types.formUnion([HKCharacteristicType(.dateOfBirth), HKCharacteristicType(.biologicalSex)])
        #endif
        return types
    }

    func requestAccess() async throws {
        try await store.requestAuthorization(toShare: [], read: authorizationTypes)
    }

    func needsAdditionalAuthorization() async -> Bool {
        guard isAvailable else { return false }
        do {
            return try await store.statusForAuthorizationRequest(toShare: [], read: authorizationTypes) == .shouldRequest
        } catch {
            if !Task.isCancelled { Self.logger.notice("Health authorization request status could not be checked.") }
            return false
        }
    }

    func readProfile(at now: Date, calendar: Calendar) -> (profile: UserProfile, age: Int?) {
        let sex: BiologicalSex
        switch try? store.biologicalSex().biologicalSex {
        case .male: sex = .male
        case .female: sex = .female
        default: sex = .unspecified
        }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let birthday = try? store.dateOfBirthComponents(), let year = birthday.year,
              let month = birthday.month, let day = birthday.day,
              let birthDate = gregorian.date(from: DateComponents(year: year, month: month, day: day)),
              let age = gregorian.dateComponents([.year], from: birthDate, to: now).year else {
            return (UserProfile(sex: sex), nil)
        }
        return (UserProfile(age: age, sex: sex), age)
    }

    func installObservers(_ onChange: @escaping @MainActor @Sendable () async -> Void) {
        guard isAvailable, observers.isEmpty else { return }
        for type in observedTypes {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, complete, error in
                guard error == nil else {
                    complete()
                    return
                }
                let completion = ObserverCompletion(call: complete)
                Task { @MainActor in
                    defer { completion.call() }
                    await onChange()
                }
            }
            observers.append(query)
            store.execute(query)
        }
    }

    // HealthKit lets the observer acknowledge delivery asynchronously. This callback has one caller.
    private struct ObserverCompletion: @unchecked Sendable {
        let call: () -> Void
    }

    func enableBackgroundDelivery() async -> Bool {
        var enabled = true
        for type in observedTypes {
            do {
                try await store.enableBackgroundDelivery(for: type, frequency: .hourly)
            } catch {
                enabled = false
            }
        }
        return enabled
    }

    func load(at now: Date, calendar: Calendar, schedule: SleepSchedule?) async throws -> HealthData {
        // Include one overnight boundary before the 14 complete days used by the baseline.
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -15, to: today) ?? today
        let workoutStart = calendar.date(byAdding: .day, value: -28, to: today) ?? today
        let basalStart = calendar.date(byAdding: .day, value: -14, to: today) ?? today
        async let workouts = readWorkouts(from: workoutStart, through: now)
        async let activeEnergy = readTotals(activeEnergyType, unit: .kilocalorie(), from: workoutStart,
                                            to: now, interval: DateComponents(minute: 30))
        async let exercise = readTotals(exerciseTimeType, unit: .minute(), from: workoutStart,
                                        to: now, interval: DateComponents(minute: 30))
        async let basal = readTotals(basalEnergyType, unit: .kilocalorie(), from: basalStart, to: today,
                                     interval: DateComponents(calendar: calendar, timeZone: calendar.timeZone, day: 1))
        async let sleepResult = readSleep(from: start, through: now)
        let outcomes = await withTaskGroup(of: ReadOutcome<[MetricSample]>.self) { group in
            for quantity in quantities {
                group.addTask { await self.readQuantity(quantity, from: start, through: now) }
            }
            var results: [ReadOutcome<[MetricSample]>] = []
            for await result in group { results.append(result) }
            return results
        }
        let sleepRead = await sleepResult
        try Task.checkCancellation()
        let records = try sleepRead.result.getUnlessUnavailable()
        var raw: [MetricSample] = []
        var failures: Set<Metric> = []
        for outcome in outcomes {
            if let samples = try outcome.result.getUnlessUnavailable() {
                raw.append(contentsOf: samples)
            } else {
                failures.insert(outcome.metric)
            }
        }
        if records == nil { failures.formUnion([.sleepMinutes, .awakeMinutes]) }
        var data = HealthData(readings: .init(quantities: raw, sleep: records ?? []))
        data.reclassify(calendar: calendar, schedule: schedule)
        let nativeRMSSD = data.samples.filter { $0.metric == .hrvRMSSD && $0.metric.accepts($0.value) }
        let nativeSlots = Set(nativeRMSSD.filter { $0.period == .night }
            .map { hrvWindow(containing: $0.sampledAt) })
        let windows = HealthSampleProcessing.hrvWindows(sleep: data.sleep, from: start, through: now,
                                                        calendar: calendar, schedule: schedule)
        let heartbeats = try await readRMSSD(windows: windows, at: now, nativeSlots: nativeSlots)
        if !nativeRMSSD.isEmpty || !heartbeats.samples.isEmpty {
            failures.remove(.hrvRMSSD)
        } else if heartbeats.failed || records == nil { failures.insert(.hrvRMSSD) }
        data.workouts = await workouts
        data.activityBuckets = HealthSampleProcessing.activityBuckets(energy: await activeEnergy, exercise: await exercise,
                                                                      samples: data.samples)
        data.dailyBasalEnergyKcal = HealthSampleProcessing.dailyBasalEnergy(await basal)
        try Task.checkCancellation()
        if failures.count == Metric.allCases.count, data.workouts.isEmpty, data.activityBuckets.isEmpty {
            throw HealthReadError.unavailable
        }
        data.derivedRMSSD = heartbeats.samples
        data.samples += heartbeats.samples
        data.failedMetrics = failures
        return data
    }

    #if os(iOS)
    nonisolated func readCurveSeries(for item: MetricCurveItem, granularity: MetricCurveGranularity,
                                     profile: UserProfile, at now: Date, calendar: Calendar) async throws -> [MetricSeriesPoint] {
        let series = MetricSeriesAggregator(for: item, granularity: granularity, at: now, calendar: calendar)
        guard var start = series.bucketStarts.first else { return [] }
        if item == .activeEnergy {
            let interval = granularity == .hourly ? DateComponents(hour: 1)
                : DateComponents(calendar: calendar, timeZone: calendar.timeZone, day: 1)
            let totals = try await cumulativeTotals(activeEnergyType, unit: .kilocalorie(), from: start,
                                                    to: now, interval: interval, includePartialDay: true)
            return series.aggregate(totals.map { MetricSeriesPoint(date: $0.key.start, value: $0.value) })
        }

        let selected = await quantities.filter { item.metrics.contains($0.metric) }
        var points: [MetricSeriesPoint] = []
        while start <= now {
            try Task.checkCancellation()
            guard let next = calendar.date(byAdding: .day, value: 14, to: start) else { break }
            // A reference day can own samples across midnight. Read the adjoining nights,
            // then retain only hours or wake/source days owned by this batch.
            let from = granularity == .hourly ? start : calendar.date(byAdding: .day, value: -1, to: start) ?? start
            let through = min(now, calendar.date(byAdding: .day, value: 1, to: next) ?? next)
            let samples = try await curveSamples(for: item, quantities: selected, from: from, through: through,
                                                 calendar: calendar, schedule: profile.sleepSchedule)
            points += series.samplePoints(samples, schedule: profile.sleepSchedule).filter { $0.date >= start && $0.date < next }
            start = next
        }
        try Task.checkCancellation()
        return series.aggregate(points)
    }

    private nonisolated func curveSamples(for item: MetricCurveItem, quantities: [Quantity], from start: Date,
                                          through end: Date, calendar: Calendar, schedule: SleepSchedule?) async throws -> [MetricSample] {
        if item == .restingHeartRate, let quantity = quantities.first {
            return try await readQuantity(quantity, from: start, through: end).result.get()
        }
        let sleepStart = calendar.date(byAdding: .day, value: -1, to: start) ?? start
        let read = await readSleep(from: sleepStart, through: end)
        let records = try read.result.getUnlessUnavailable()
        let sleep = HealthSampleProcessing.sleepEpisodes(from: records ?? [], calendar: calendar, schedule: schedule)
        if item.dimension == .sleep {
            guard records != nil else { throw HealthReadError.unavailable }
            return sleep.flatMap(\.samples)
        }
        var raw: [MetricSample] = []
        var readAny = false
        for quantity in quantities {
            try Task.checkCancellation()
            let read = await readQuantity(quantity, from: start, through: end)
            if let values = try read.result.getUnlessUnavailable() {
                raw += values
                readAny = true
            }
        }
        var samples = HealthSampleProcessing.classify(raw, sleep: sleep, calendar: calendar, schedule: schedule)
        if item == .nightHRV {
            let slots = Set(samples.filter { $0.metric == .hrvRMSSD && $0.period == .night && $0.metric.accepts($0.value) }
                .map { hrvWindow(containing: $0.sampledAt) })
            let span = DateInterval(start: start, end: end)
            let windows = HealthSampleProcessing.hrvWindows(sleep: sleep, from: start, through: end, calendar: calendar,
                                                             schedule: schedule).compactMap { window -> HealthSampleProcessing.HRVWindow? in
                guard let clipped = window.interval.intersection(with: span), clipped.duration > 0 else { return nil }
                return .init(interval: clipped, wake: window.wake, estimated: window.estimated)
            }
            let derived = try await readRMSSD(windows: windows, at: end, nativeSlots: slots)
            samples += derived.samples
            readAny = readAny || !derived.failed
        }
        guard readAny else { throw HealthReadError.unavailable }
        return samples
    }
    #endif

    private func readTotals(_ type: HKQuantityType, unit: HKUnit, from start: Date, to end: Date,
                            interval: DateComponents) async -> [DateInterval: Double] {
        do {
            return try await cumulativeTotals(type, unit: unit, from: start, to: end, interval: interval, includePartialDay: false)
        } catch {
            if !Task.isCancelled { Self.logger.notice("Activity statistics unavailable for \(type.identifier, privacy: .public).") }
            return [:]
        }
    }

    private nonisolated func cumulativeTotals(_ type: HKQuantityType, unit: HKUnit, from start: Date, to end: Date,
                                              interval: DateComponents, includePartialDay: Bool) async throws -> [DateInterval: Double] {
        guard start < end else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
        let query = HKStatisticsCollectionQueryDescriptor(predicate: .quantitySample(type: type, predicate: predicate),
                                                          options: .cumulativeSum, anchorDate: start,
                                                          intervalComponents: interval)
        let statistics = try await query.result(for: store)
        var totals: [DateInterval: Double] = [:]
        for row in statistics.statistics() where row.startDate >= start && row.startDate < end {
            let intervalEnd = min(row.endDate, end)
            guard intervalEnd > row.startDate,
                  let total = row.sumQuantity()?.doubleValue(for: unit), total.isFinite, total >= 0 else { continue }
            if !includePartialDay && (total == 0 || (interval.day != nil && row.endDate > end)) { continue }
            totals[DateInterval(start: row.startDate, end: intervalEnd)] = total
        }
        return totals
    }

    private func readWorkouts(from start: Date, through now: Date) async -> [WorkoutRecord] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictEndDate)
        let workouts: [HKWorkout]
        do {
            let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [])
            workouts = try await query.result(for: store).filter {
                $0.startDate < $0.endDate && $0.endDate >= start && $0.endDate <= now
            }
        } catch {
            if !Task.isCancelled { Self.logger.notice("Workout records could not be read.") }
            return []
        }
        guard !workouts.isEmpty, !Task.isCancelled else { return [] }
        var efforts: [UUID: Double] = [:]
        if #available(iOS 18.0, watchOS 11.0, *) {
            efforts = await readEfforts(for: predicate, at: now)
        }
        let heartRate = HKQuantityType(.heartRate)
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return workouts.compactMap { workout in
            let interval = DateInterval(start: workout.startDate, end: workout.endDate)
            var energy = workout.statistics(for: activeEnergyType)?.sumQuantity()
            if #unavailable(iOS 18.0, watchOS 11.0) {
                energy = energy ?? workout.totalEnergyBurned
            }
            let activeDuration = workout.duration.isFinite && workout.duration > 0
                ? min(workout.duration, interval.duration) : nil
            return WorkoutRecord(interval: interval, category: Self.category(for: workout.workoutActivityType),
                                 averageHeartRate: workout.statistics(for: heartRate)?.averageQuantity()?.doubleValue(for: bpm),
                                 activeEnergyKcal: energy?.doubleValue(for: .kilocalorie()),
                                 effortScore: efforts[workout.uuid], activeDuration: activeDuration)
        }
    }

    @available(iOS 18.0, watchOS 11.0, *)
    private func readEfforts(for predicate: NSPredicate, at now: Date) async -> [UUID: Double] {
        // Query the relationships because editing effort after a workout can move its sample outside the workout's interval.
        let query = HKWorkoutEffortRelationshipQueryDescriptor(predicate: predicate, anchor: nil, option: .default)
        let effortType = HKQuantityType(.workoutEffortScore)
        let estimatedType = HKQuantityType(.estimatedWorkoutEffortScore)
        var recorded: [UUID: (value: Double, date: Date)] = [:]
        var estimated = recorded
        do {
            let relationships = try await query.result(for: store).relationships
            for relationship in relationships where relationship.activity == nil {
                let id = relationship.workout.uuid
                for case let sample as HKQuantitySample in relationship.samples ?? [] where sample.endDate <= now {
                    let type = sample.quantityType
                    guard type == effortType || type == estimatedType else { continue }
                    let value = sample.quantity.doubleValue(for: .appleEffortScore())
                    guard (1...10).contains(value) else { continue }
                    if type == effortType, recorded[id].map({ $0.date < sample.endDate }) ?? true {
                        recorded[id] = (value, sample.endDate)
                    } else if type == estimatedType, estimated[id].map({ $0.date < sample.endDate }) ?? true {
                        estimated[id] = (value, sample.endDate)
                    }
                }
            }
        } catch {
            if !Task.isCancelled { Self.logger.notice("Workout effort could not be read. Using available workout statistics.") }
        }
        return recorded.merging(estimated) { user, _ in user }.mapValues(\.value)
    }

    private static func category(for activity: HKWorkoutActivityType) -> WorkoutCategory {
        switch activity {
        case .running, .cycling, .swimming, .rowing, .elliptical, .stairClimbing, .stairs,
             .stepTraining, .jumpRope, .crossCountrySkiing, .cardioDance, .wheelchairRunPace:
            return .cardio
        case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining:
            return .strength
        case .highIntensityIntervalTraining, .basketball, .soccer, .rugby, .hockey, .boxing,
             .kickboxing, .martialArts, .americanFootball, .australianFootball, .handball, .lacrosse,
             .racquetball, .squash, .tennis, .waterPolo, .wrestling:
            return .hiit
        case .walking, .wheelchairWalkPace, .yoga, .flexibility, .taiChi, .mindAndBody,
             .preparationAndRecovery, .cooldown, .pilates:
            return .recovery
        // HealthKit offers HIIT and cross training, with no separate CrossFit activity type.
        default:
            return .mixed
        }
    }

    private struct ReadOutcome<Value: Sendable>: Sendable {
        let metric: Metric
        let result: Result<Value, Error>
    }

    private nonisolated func readRMSSD(windows: [HealthSampleProcessing.HRVWindow], at now: Date,
                           nativeSlots: Set<Int>) async throws -> (samples: [MetricSample], failed: Bool) {
        guard let start = windows.map(\.interval.start).min(), let end = windows.map(\.interval.end).max()
        else { return ([], false) }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let query = HKSampleQueryDescriptor(predicates: [.heartbeatSeries(predicate)], sortDescriptors: [])
        var samples: [MetricSample] = []
        var failed = false
        do {
            for series in try await query.result(for: store) {
                try Task.checkCancellation()
                let span = DateInterval(start: series.startDate, end: series.endDate)
                let matching = windows.filter { window in
                    guard let overlap = window.interval.intersection(with: span), overlap.duration > 0 else { return false }
                    let slots = hrvWindow(containing: overlap.start)...hrvWindow(containing: overlap.end)
                    return !slots.allSatisfy(nativeSlots.contains)
                }
                guard !matching.isEmpty else { continue }
                do {
                    var beats: [HeartbeatRMSSD.Beat] = []
                    for try await beat in HKHeartbeatSeriesQueryDescriptor(series).results(for: store) {
                        let date = series.startDate.addingTimeInterval(beat.timeIntervalSinceStart)
                        if date <= now { beats.append(.init(at: date, precededByGap: beat.precededByGap)) }
                    }
                    for window in matching {
                        let estimates = HeartbeatRMSSD.segments(beats, in: window.interval, wake: window.wake).filter {
                            !nativeSlots.contains(hrvWindow(containing: $0.sampledAt))
                        }
                        samples += window.estimated ? estimates.map {
                            MetricSample($0.metric, $0.value, at: $0.sampledAt, period: .night,
                                         referenceDate: $0.referenceDate, estimatedNight: true)
                        } : estimates
                    }
                } catch {
                    try Task.checkCancellation()
                    if (error as? HKError)?.code == .errorDatabaseInaccessible { throw HealthReadError.protectedData }
                    failed = true
                }
            }
        } catch {
            try Task.checkCancellation()
            if error is HealthReadError || (error as? HKError)?.code == .errorDatabaseInaccessible {
                throw HealthReadError.protectedData
            }
            failed = true
        }
        return (samples, failed)
    }

    private nonisolated func readQuantity(_ quantity: Quantity, from start: Date, through end: Date) async -> ReadOutcome<[MetricSample]> {
        do {
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
            let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: quantity.type, predicate: predicate)],
                                                sortDescriptors: [])
            let samples = try await query.result(for: store).map {
                MetricSample(quantity.metric, $0.quantity.doubleValue(for: quantity.unit) * quantity.multiplier,
                             at: $0.endDate, referenceDate: quantity.metric == .restingHeartRate ? $0.startDate : nil)
            }
            return .init(metric: quantity.metric, result: .success(samples))
        } catch {
            return .init(metric: quantity.metric, result: .failure(error))
        }
    }

    private nonisolated func readSleep(from start: Date, through end: Date) async -> ReadOutcome<[HealthSampleProcessing.SleepRecord]> {
        do {
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
            let query = HKSampleQueryDescriptor(predicates: [.categorySample(type: sleepType, predicate: predicate)],
                                                sortDescriptors: [])
            let samples = try await query.result(for: store).compactMap { sample -> HealthSampleProcessing.SleepRecord? in
                guard sample.endDate > sample.startDate,
                      let value = HKCategoryValueSleepAnalysis(rawValue: sample.value) else { return nil }
                let kind: HealthSampleProcessing.SleepKind
                switch value {
                case .awake: kind = .awake
                case .asleepCore: kind = .core
                case .asleepDeep: kind = .deep
                case .asleepREM: kind = .rem
                case .asleepUnspecified: kind = .asleep
                default: return nil
                }
                return .init(interval: DateInterval(start: sample.startDate, end: sample.endDate),
                             kind: kind, source: sample.sourceRevision.source.bundleIdentifier)
            }
            return .init(metric: .sleepMinutes, result: .success(samples))
        } catch {
            return .init(metric: .sleepMinutes, result: .failure(error))
        }
    }
}

enum HealthReadError: Error { case protectedData, unavailable }

private extension Result where Failure == Error {
    func getUnlessUnavailable() throws -> Success? {
        switch self {
        case .success(let value): return value
        case .failure(let error):
            if (error as? HKError)?.code == .errorDatabaseInaccessible { throw HealthReadError.protectedData }
            return nil
        }
    }
}
