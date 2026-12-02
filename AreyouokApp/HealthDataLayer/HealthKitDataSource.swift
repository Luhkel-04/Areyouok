import Foundation
import HealthKit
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

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var readTypes: Set<HKSampleType> { Set(quantities.map { $0.type as HKSampleType } + [sleepType, heartbeatType]) }

    func requestAccess() async throws {
        var types = Set(readTypes.map { $0 as HKObjectType })
        #if os(iOS)
        types.formUnion([HKCharacteristicType(.dateOfBirth), HKCharacteristicType(.biologicalSex)])
        #endif
        try await store.requestAuthorization(toShare: [], read: types)
    }

    func readProfile(at now: Date, calendar: Calendar) -> UserProfile {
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
            return UserProfile(sex: sex)
        }
        return UserProfile(age: age, sex: sex)
    }

    func installObservers(_ onChange: @escaping @MainActor @Sendable () async -> Void) {
        guard isAvailable, observers.isEmpty else { return }
        for type in readTypes {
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
        for type in readTypes {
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
        if failures.count == Metric.allCases.count { throw HealthReadError.unavailable }
        data.derivedRMSSD = heartbeats.samples
        data.samples += heartbeats.samples
        data.failedMetrics = failures
        return data
    }

    private struct ReadOutcome<Value: Sendable>: Sendable {
        let metric: Metric
        let result: Result<Value, Error>
    }

    private func readRMSSD(windows: [HealthSampleProcessing.HRVWindow], at now: Date,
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

    private func readQuantity(_ quantity: Quantity, from start: Date, through end: Date) async -> ReadOutcome<[MetricSample]> {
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

    private func readSleep(from start: Date, through end: Date) async -> ReadOutcome<[HealthSampleProcessing.SleepRecord]> {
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
