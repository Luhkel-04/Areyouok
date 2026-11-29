import Foundation
import HealthKit
import AreyouokCore

@MainActor
final class HealthKitDataSource {
    private let store = HKHealthStore()
    private var observers: [HKObserverQuery] = []

    private struct Quantity {
        let metric: Metric
        let type: HKQuantityType
        let unit: HKUnit
        var multiplier = 1.0
    }

    private let quantities: [Quantity] = [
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
        try await store.requestAuthorization(toShare: [], read: Set(readTypes.map { $0 as HKObjectType }))
    }

    func installObservers(_ onChange: @escaping @MainActor () async -> Void) {
        guard isAvailable, observers.isEmpty else { return }
        for type in readTypes {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, complete, error in
                guard error == nil else {
                    complete()
                    return
                }
                Task { @MainActor in
                    defer { complete() }
                    await onChange()
                }
            }
            observers.append(query)
            store.execute(query)
        }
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

    func load(at now: Date, calendar: Calendar) async throws -> HealthData {
        // Include one overnight boundary before the 14 complete days used by the baseline.
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -15, to: today) ?? today
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictEndDate)
        async let sleepResult = readSleep(predicate: predicate)
        let outcomes = await withTaskGroup(of: ReadOutcome<[MetricSample]>.self) { group in
            for quantity in quantities {
                group.addTask { await self.readQuantity(quantity, predicate: predicate) }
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
        let sleep = HealthSampleProcessing.sleepEpisodes(from: records ?? [], calendar: calendar)
        let heartbeats = try await readRMSSD(sleep: sleep, at: now)
        if heartbeats.failed || records == nil { failures.insert(.hrvRMSSD) }
        if failures.count == Metric.allCases.count { throw HealthReadError.unavailable }
        let samples = HealthSampleProcessing.classify(raw, sleep: sleep, calendar: calendar)
            + sleep.flatMap(\.samples) + heartbeats.samples
        return HealthData(samples: samples, sleep: sleep, failedMetrics: failures)
    }

    private struct ReadOutcome<Value> {
        let metric: Metric
        let result: Result<Value, Error>
    }

    private func readRMSSD(sleep: [SleepEpisode], at now: Date) async throws -> (samples: [MetricSample], failed: Bool) {
        guard let first = sleep.first, let last = sleep.last else { return ([], false) }
        let predicate = HKQuery.predicateForSamples(withStart: first.interval.start, end: last.interval.end)
        let query = HKSampleQueryDescriptor(predicates: [.heartbeatSeries(predicate)], sortDescriptors: [])
        var samples: [MetricSample] = []
        var failed = false
        do {
            for series in try await query.result(for: store) {
                try Task.checkCancellation()
                let span = DateInterval(start: series.startDate, end: series.endDate)
                let episodes = sleep.filter { $0.interval.intersects(span) }
                guard !episodes.isEmpty else { continue }
                do {
                    var beats: [HeartbeatRMSSD.Beat] = []
                    for try await beat in HKHeartbeatSeriesQueryDescriptor(series).results(for: store) {
                        let date = series.startDate.addingTimeInterval(beat.timeIntervalSinceStart)
                        if date <= now { beats.append(.init(at: date, precededByGap: beat.precededByGap)) }
                    }
                    for episode in episodes {
                        for window in episode.asleepIntervals ?? [episode.interval] where window.intersects(span) {
                            samples += HeartbeatRMSSD.segments(beats, in: window, wake: episode.interval.end)
                        }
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

    private func readQuantity(_ quantity: Quantity, predicate: NSPredicate) async -> ReadOutcome<[MetricSample]> {
        do {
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

    private func readSleep(predicate: NSPredicate) async -> ReadOutcome<[HealthSampleProcessing.SleepRecord]> {
        do {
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
