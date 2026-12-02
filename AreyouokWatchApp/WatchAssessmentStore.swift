import Foundation
import Observation
import WidgetKit
import AreyouokCore

@MainActor
@Observable
final class WatchAssessmentStore {
    private struct Saved: Codable {
        var phoneStamp: SyncStamp?
        var preferences = SyncedPreferences(.default)
        var headline: SyncedHeadline?
        var check: SyncedSelfCheck?
        var quickCheck: QuickCheckSummary?
        var outbox: [SyncPayload] = []
    }

    private var saved = Saved()
    @ObservationIgnored private let health = HealthKitDataSource()
    @ObservationIgnored let connection = ConnectivitySession()
    @ObservationIgnored private var data = HealthData()
    @ObservationIgnored private var baselineDay: Date?
    @ObservationIgnored private var baseline: PersonalBaseline
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var readHealthOnce = false
    @ObservationIgnored private var widgetSnapshot: WidgetVitalitySnapshot?
    @ObservationIgnored private var lastQueryAt: Date?
    private let file = URL.applicationSupportDirectory.appendingPathComponent("watch-assessment.json")
    private(set) var snapshot: VitalitySnapshot
    private(set) var status: String?
    private(set) var storageIssue: String?
    private(set) var requestingAccess = false
    private(set) var requestedAccess = UserDefaults.standard.bool(forKey: "watchHealthAccess")

    init() {
        let now = Date()
        let initial = PersonalBaselineEngine().build(history: [], at: now, calendar: .current)
        baseline = initial
        snapshot = LocalVitalityEngine.assess(.init(), baseline: initial, at: now, calendar: .current)
        load()
        assess()
        connection.receive = { [weak self] in self?.receive($0) ?? false }
        connection.ready = { [weak self] in self?.retryDelivery() }
        connection.activate()
    }

    var headline: String {
        if let alert = SafetyGuardrail.alert(for: snapshot.feeling) { return alert.headline }
        if let advice = saved.headline,
           advice.matches(level: snapshot.level, check: saved.check, at: snapshot.assessedAt, calendar: .current) {
            return advice.headline
        }
        return LocalAdvisor.advice(for: snapshot).headline
    }

    private func load() {
        guard !loaded else { return }
        do {
            saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            loaded = true
            storageIssue = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            loaded = true
        } catch {
            storageIssue = "暂时无法读取手表记录，请解锁后重试。"
        }
    }

    @discardableResult private func persist() -> Bool {
        guard loaded else { return false }
        guard dirty else { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var url = file
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try url.setResourceValues(attributes)
            dirty = false
            storageIssue = nil
            return true
        } catch {
            storageIssue = "手表记录暂未保存，稍后重试。"
            return false
        }
    }

    func retryDelivery() {
        load()
        if persist() { saved.outbox.forEach(connection.deliver) }
    }

    func requestAccess() async {
        guard !requestingAccess else { return }
        requestingAccess = true
        defer { requestingAccess = false }
        guard health.isAvailable else { status = "这台手表暂时无法读取健康数据。"; return }
        do {
            try await health.requestAccess()
            requestedAccess = true
            UserDefaults.standard.set(true, forKey: "watchHealthAccess")
            await refresh()
        } catch { status = "未能连接苹果健康，请重试。" }
    }

    func refresh() async {
        load()
        connection.readApplicationContext()
        retryDelivery()
        assess()
        guard requestedAccess else { return }
        if let readTask { await readTask.value; return }
        lastQueryAt = Date()
        let id = UUID()
        readID = id
        let task = Task {
            defer { if readID == id { readTask = nil } }
            do {
                let result = try await health.load(at: Date(), calendar: .current, schedule: saved.preferences.sleepSchedule)
                guard !Task.isCancelled, readID == id else { return }
                data = result
                readHealthOnce = true
                baselineDay = nil
                status = result.samples.isEmpty ? "还没有可读样本，可检查健康读取权限。" : nil
            } catch {
                guard !Task.isCancelled, readID == id else { return }
                status = (error as? HealthReadError) == .protectedData ? "手表已锁定，解锁后补读。" : "健康数据暂时不可读。"
            }
            assess()
        }
        readTask = task
        await task.value
    }

    func refreshIfDue() async {
        if requestedAccess, Date().timeIntervalSince(lastQueryAt ?? .distantPast) >= 300 {
            await refresh()
        } else {
            assess()
            retryDelivery()
        }
    }

    private func assess(updateWidget: Bool = false) {
        let now = Date(), calendar = Calendar.current
        let profile = saved.preferences.profile
        let day = calendar.startOfDay(for: now)
        if baselineDay != day {
            baseline = PersonalBaselineEngine().build(history: data.samples, profile: profile, at: now, calendar: calendar)
            baselineDay = day
        }
        let sleep = data.latestSleep(at: now)
        snapshot = LocalVitalityEngine.assess(.init(samples: data.samples, sleepStages: sleep?.stages,
                                                    quickCheck: saved.quickCheck, context: saved.check?.context ?? .other,
                                                    feeling: saved.check?.feeling ?? .unreported, mainSleep: sleep?.interval),
                                              baseline: baseline, profile: profile, at: now, calendar: calendar)
        // During cold launch keep the last measured complication until the first read returns.
        guard loaded else { return }
        if requestedAccess, !readHealthOnce, snapshot.score == nil, snapshot.feeling != .unwell,
           let previous = WidgetSnapshotStore.read(), !previous.safetyAlert { return }
        let next = WidgetVitalitySnapshot(snapshot, calendar: calendar)
        if !updateWidget, let previous = widgetSnapshot, previous.score == next.score, previous.safetyAlert == next.safetyAlert,
           previous.shortAdvice == next.shortAdvice, previous.sampledAt == next.sampledAt,
           now.timeIntervalSince(previous.updatedAt) < 900 { return }
        do {
            try WidgetSnapshotStore.write(next)
            widgetSnapshot = next
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshotStore.kind)
        } catch { storageIssue = "表盘共享数据暂不可用，请检查 App Group 配置。" }
    }

    @discardableResult func submit(context: ActivityContext, feeling: Feeling) -> Bool {
        load()
        guard loaded else { return false }
        let check = SyncedSelfCheck(context: context, feeling: feeling)
        saved.check = check
        saved.headline = nil
        saved.outbox.append(SyncPayload(.selfCheck(context: context, feeling: feeling), stamp: check.stamp))
        dirty = true
        assess(updateWidget: true)
        retryDelivery()
        return !dirty
    }

    func complete(_ summary: QuickCheckSummary) {
        load()
        guard loaded else { return }
        saved.quickCheck = summary
        saved.outbox.append(SyncPayload(.quickCheck(summary)))
        dirty = true
        assess(updateWidget: true)
        retryDelivery()
    }

    private func receive(_ payload: SyncPayload) -> Bool {
        load()
        guard loaded else { return false }
        switch payload.body {
        case .receipt(let id):
            saved.outbox.removeAll { $0.stamp.eventID == id }
        case .phone(let state):
            if let previous = saved.phoneStamp, payload.stamp <= previous { return persist() }
            let old = saved.preferences
            saved.phoneStamp = payload.stamp
            saved.preferences = state.preferences
            if let check = state.check, check.supersedes(saved.check) { saved.check = check }
            saved.headline = state.advice
            if old != state.preferences { baselineDay = nil }
            if old.sleepSchedule != state.preferences.sleepSchedule {
                readTask?.cancel()
                readTask = nil
                readID = UUID()
                data.reclassify(calendar: .current, schedule: state.preferences.sleepSchedule)
                Task { await refresh() }
            }
            assess(updateWidget: true)
        default: return false
        }
        dirty = true
        return persist()
    }
}
