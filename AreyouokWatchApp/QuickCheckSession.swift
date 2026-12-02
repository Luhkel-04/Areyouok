import Foundation
import HealthKit
import Observation
import AreyouokCore

@MainActor
@Observable
final class QuickCheckSession: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private(set) var lifecycle = QuickCheckLifecycle()
    private(set) var bpm: Double?
    private(set) var remaining = 0
    private(set) var message: String?
    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var window: DateInterval?
    @ObservationIgnored private var readings: [(at: Date, bpm: Double)] = []
    @ObservationIgnored private var latestReadingAt: Date?
    @ObservationIgnored private var onResult: ((QuickCheckSummary) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var collecting = false
    @ObservationIgnored private var recovering = false

    func start(seconds: Int, onResult: @escaping (QuickCheckSummary) -> Void) async {
        guard !recovering, [30, 60].contains(seconds), let id = lifecycle.begin() else { return }
        self.onResult = onResult
        remaining = seconds
        bpm = nil
        message = nil
        let workout = HKObjectType.workoutType()
        let pulse = HKQuantityType(.heartRate)
        do {
            if store.authorizationStatus(for: workout) == .notDetermined {
                try await store.requestAuthorization(toShare: [workout], read: [pulse])
            }
            guard lifecycle.id == id else { return }
            guard store.authorizationStatus(for: workout) == .sharingAuthorized else {
                abort(id, error: "即时检测需要体能训练权限，可在「健康」中开启。")
                return
            }
            let config = HKWorkoutConfiguration()
            config.activityType = .mindAndBody
            config.locationType = .indoor
            let workoutSession = try HKWorkoutSession(healthStore: store, configuration: config)
            let live = workoutSession.associatedWorkoutBuilder()
            session = workoutSession
            builder = live
            let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            for type in source.typesToCollect where type != pulse { source.disableCollection(for: type) }
            source.enableCollection(for: pulse, predicate: nil)
            live.dataSource = source
            live.shouldCollectWorkoutEvents = false
            live.delegate = self
            workoutSession.delegate = self
            let start = Date()
            workoutSession.startActivity(with: start)
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.abort(id, error: "心率采集未能启动，请重试。")
            }
            try await live.beginCollection(at: start)
            guard lifecycle.id == id, lifecycle.phase == .preparing else { return }
            collecting = true
            runIfReady(id)
        } catch { abort(id, error: "即时检测启动失败，请检查权限后重试。") }
    }

    private func runIfReady(_ id: UUID) {
        guard collecting, started, lifecycle.run(id) else { return }
        timer?.cancel()
        let seconds = remaining
        window = DateInterval(start: Date(), duration: TimeInterval(seconds))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        timer = Task {
            do {
                while clock.now < deadline {
                    let duration = clock.now.duration(to: deadline).components
                    remaining = max(0, Int(duration.seconds) + (duration.attoseconds > 0 ? 1 : 0))
                    try await Task.sleep(for: .milliseconds(250))
                }
                guard lifecycle.id == id else { return }
                remaining = 0
                finish(id)
            } catch {}
        }
    }

    func cancel() {
        if let id = lifecycle.id { abort(id, error: nil) }
    }

    private func abort(_ id: UUID, error: String?) {
        guard lifecycle.stop(id, cancelled: true) else { return }
        message = error
        release(id, failed: error != nil)
    }

    private func finish(_ id: UUID) {
        guard lifecycle.stop(id, cancelled: false), let window else { return }
        // A missing stop or collection callback must still reach discardWorkout.
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.abort(id, error: "采集结束超时，请重测。")
        }
        session?.stopActivity(with: window.end)
    }

    private func endCollection(_ id: UUID, at stoppedAt: Date) {
        guard collecting, let builder, let window else { return }
        collecting = false
        let summary = QuickCheckAggregator.summarize(readings, in: window)
        builder.endCollection(withEnd: stoppedAt) { [weak self] success, _ in
            Task { @MainActor in
                guard let self, self.lifecycle.id == id, self.lifecycle.phase == .finishing else { return }
                guard success else { self.abort(id, error: "采集被中断，请重测。"); return }
                let publish = self.onResult
                self.message = summary == nil ? "有效心率太少，请贴紧手表后重测。" : "检测完成，活力分已更新。"
                self.release(id, failed: summary == nil)
                if let summary { publish?(summary) }
            }
        }
    }

    private func release(_ id: UUID, failed: Bool) {
        guard lifecycle.id == id else { return }
        timer?.cancel()
        timer = nil
        session?.delegate = nil
        builder?.delegate = nil
        session?.end()
        builder?.discardWorkout()
        builder = nil
        session = nil
        window = nil
        onResult = nil
        readings.removeAll()
        latestReadingAt = nil
        collecting = false
        started = false
        lifecycle.released(id, failed: failed)
    }

    func recover() async {
        guard !recovering, session == nil else { return }
        recovering = true
        defer { recovering = false }
        do {
            if let abandoned = try await store.recoverActiveWorkoutSession() {
                let abandonedBuilder = abandoned.associatedWorkoutBuilder()
                abandoned.end()
                abandonedBuilder.discardWorkout()
                message = "上次检测已中断，可重新开始。"
            }
        } catch { message = "系统未能恢复上次检测。" }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo state: HKWorkoutSessionState,
                                    from previous: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard session === workoutSession, let id = lifecycle.id else { return }
            switch state {
            case .running:
                started = true
                runIfReady(id)
            case .stopped where lifecycle.phase == .finishing:
                endCollection(id, at: date)
            case .paused, .stopped, .ended:
                abort(id, error: "检测已中断，请重测。")
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard session === workoutSession, let id = lifecycle.id else { return }
            abort(id, error: "检测已中断，请重测。")
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let pulse = HKQuantityType(.heartRate)
        guard types.contains(pulse), let statistics = workoutBuilder.statistics(for: pulse),
              let date = statistics.mostRecentQuantityDateInterval()?.end,
              let value = statistics.mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute())),
              Metric.heartRate.accepts(value) else { return }
        Task { @MainActor in
            guard builder === workoutBuilder, lifecycle.phase == .preparing || lifecycle.phase == .running,
                  window?.contains(date) == true else { return }
            readings.append((date, value))
            if date >= (latestReadingAt ?? .distantPast) {
                bpm = value
                latestReadingAt = date
            }
        }
    }
}
