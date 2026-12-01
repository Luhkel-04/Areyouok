import Foundation
import Observation
import UIKit
import AreyouokCore

@MainActor
@Observable
final class AssessmentStore {
    enum HealthStatus {
        case needsPermission, unavailable, reading, ready, protectedData, failed
    }

    enum AdviceStatus {
        case local(String?), loading, remote
    }

    enum DecisionState {
        case idle
        case loading(question: String)
        case loaded(question: String, advice: DecisionAdvice)
        case failed(String)
    }

    struct ProfilePreferences: Codable, Equatable {
        var ageBand: AgeBand?
        var isOlderAdult = false
        var sex: BiologicalSex?
        var sleepSchedule: SleepSchedule?

        func profile(using health: UserProfile) -> UserProfile {
            UserProfile(ageBand: ageBand ?? health.ageBand, sex: sex ?? health.sex, sleepSchedule: sleepSchedule,
                        isOlderAdult: ageBand == nil ? health.isOlderAdult : isOlderAdult)
        }
    }

    private(set) var snapshot: VitalitySnapshot
    private(set) var baseline: PersonalBaseline
    private(set) var sleep: SleepEpisode?
    private(set) var healthStatus: HealthStatus = .needsPermission
    private(set) var lastReadAt: Date?
    private(set) var adviceStatus: AdviceStatus = .local(nil)
    private(set) var decisionState: DecisionState = .idle
    private(set) var settings: AdvisorSettings
    private(set) var hasAdvisorKey = false
    private(set) var profilePreferences: ProfilePreferences
    private(set) var userProfile: UserProfile
    private(set) var mockProfile: MockProfile?
    private(set) var backgroundDelivery: Bool?
    private(set) var failedMetrics: Set<Metric> = []
    private(set) var historyIssue = false
    private(set) var isRequestingHealthAccess = false
    private(set) var isSelfChecking = false
    private var cloudAdvice: VitalityAdvice?
    private var history = AssessmentHistory()
    private var mockHistory = AssessmentHistory()

    @ObservationIgnored private let health = HealthKitDataSource()
    @ObservationIgnored private let historyFile = AssessmentHistoryStore()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var healthProfile = UserProfile.default
    @ObservationIgnored private var historyLoaded = false
    @ObservationIgnored private var historyNeedsSave = false
    @ObservationIgnored private var data = HealthData()
    @ObservationIgnored private var baselineDay: Date?
    @ObservationIgnored private var healthTask: Task<Bool, Never>?
    @ObservationIgnored private var healthTaskID = UUID()
    @ObservationIgnored private var adviceTask: Task<Void, Never>?
    @ObservationIgnored private var adviceID = UUID()
    @ObservationIgnored private var advisedSnapshot: VitalitySnapshot?
    @ObservationIgnored private var decisionTask: Task<Void, Never>?
    @ObservationIgnored private var decisionID = UUID()
    @ObservationIgnored private var decisionSnapshot: VitalitySnapshot?
    @ObservationIgnored private var selfCheckTask: Task<Void, Never>?
    @ObservationIgnored private var selfCheckID = UUID()
    @ObservationIgnored private var observationTask: Task<Void, Never>?

    init() {
        let now = Date()
        let calendar = Calendar.current
        let preferences = UserDefaults.standard.data(forKey: "profilePreferences")
            .flatMap { try? JSONDecoder().decode(ProfilePreferences.self, from: $0) } ?? ProfilePreferences()
        let profile = preferences.profile(using: .default)
        profilePreferences = preferences
        userProfile = profile
        let baseline = PersonalBaselineEngine().build(history: [], profile: profile, at: now, calendar: calendar)
        self.baseline = baseline
        snapshot = LocalVitalityEngine.assess(AssessmentInput(), baseline: baseline, profile: profile, at: now, calendar: calendar)
        settings = UserDefaults.standard.data(forKey: "advisorSettings")
            .flatMap { try? JSONDecoder().decode(AdvisorSettings.self, from: $0) } ?? AdvisorSettings()
        mockProfile = UserDefaults.standard.string(forKey: "mockProfile").flatMap(MockProfile.init(rawValue:))
        refreshAdvisorKeyStatus()
    }

    var advice: VitalityAdvice {
        SafetyGuardrail.alert(for: snapshot.feeling) ?? cloudAdvice ?? LocalAdvisor.advice(for: snapshot)
    }

    var decisionUnavailableMessage: String? {
        if mockProfile != nil { return "请前往设置关闭模拟数据。" }
        if !settings.allowsSending || !settings.allowsSendingUserInput { return "请前往设置开启两项 AI 发送授权。" }
        if !hasAdvisorKey { return "请前往设置填写 API Key。" }
        return nil
    }

    var canRefreshInBackground: Bool {
        mockProfile == nil && health.isAvailable && defaults.bool(forKey: "didRequestHealthAccess")
    }

    var daily: [DailyAssessment] { mockProfile == nil ? history.daily : mockHistory.daily }
    var selfChecks: [SelfCheckRecord] {
        (mockProfile == nil ? history.checks : mockHistory.checks).sorted { $0.date > $1.date }
    }

    func updateFreshness() {
        guard lastReadAt != nil else { return }
        // Mock profiles describe an instant so a fixture remains reproducible while inspecting it.
        guard mockProfile == nil else { return }
        updateAssessment(context: snapshot.context, feeling: snapshot.feeling)
    }

    func refreshForeground() async {
        refreshAdvisorKeyStatus()
        let read = await refreshLocal()
        guard read, !Task.isCancelled, !isSelfChecking, adviceTask == nil,
              UIApplication.shared.applicationState == .active else { return }
        requestAdvice()
    }

    func refreshInBackground() async -> Bool {
        guard canRefreshInBackground else { return true }
        return await refreshLocal()
    }

    func startObservingIfNeeded() {
        guard canRefreshInBackground else { return }
        // Register synchronously at launch so a HealthKit background wake has observers ready.
        health.installObservers { [weak self] in
            guard let self, canRefreshInBackground else { return }
            await refreshAfterObservation()
        }
        guard observationTask == nil, backgroundDelivery == nil else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            backgroundDelivery = await health.enableBackgroundDelivery()
            observationTask = nil
        }
    }

    func requestHealthAccess() async {
        guard mockProfile == nil, !isRequestingHealthAccess else { return }
        guard health.isAvailable else { healthStatus = .unavailable; return }
        isRequestingHealthAccess = true
        defer { isRequestingHealthAccess = false }
        do {
            try await health.requestAccess()
            defaults.set(true, forKey: "didRequestHealthAccess")
            backgroundDelivery = nil
            startObservingIfNeeded()
            await refreshForeground()
        } catch {
            if mockProfile == nil { healthStatus = .failed }
        }
    }

    func setMockProfile(_ profile: MockProfile?) async {
        guard mockProfile != profile else { return }
        healthTask?.cancel()
        healthTask = nil
        healthTaskID = UUID()
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        mockProfile = profile
        defaults.set(profile?.rawValue, forKey: "mockProfile")
        mockHistory = AssessmentHistory()
        data = HealthData()
        baselineDay = nil
        sleep = nil
        failedMetrics = []
        lastReadAt = nil
        updateAssessment(context: snapshot.context, feeling: snapshot.feeling)
        if profile == nil { startObservingIfNeeded() }
        await refreshForeground()
    }

    func updateProfile(_ preferences: ProfilePreferences) {
        guard preferences != profilePreferences,
              let encoded = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(encoded, forKey: "profilePreferences")
        let scheduleChanged = preferences.sleepSchedule != profilePreferences.sleepSchedule
        profilePreferences = preferences
        userProfile = preferences.profile(using: healthProfile)
        let now = mockProfile == nil ? Date() : snapshot.assessedAt
        let calendar = Calendar.current
        if scheduleChanged && mockProfile == nil {
            healthTask?.cancel()
            healthTask = nil
            healthTaskID = UUID()
            data.reclassify(calendar: calendar, schedule: userProfile.sleepSchedule)
        }
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        baselineDay = nil
        updateAssessment(context: snapshot.context, feeling: snapshot.feeling, at: now, calendar: calendar)
        updateTrend(at: now, calendar: calendar)
        if scheduleChanged && canRefreshInBackground {
            Task { [weak self] in _ = await self?.refreshLocal() }
        }
    }

    func reportUnwell() {
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        updateAssessment(context: snapshot.context, feeling: .unwell)
    }

    func runSelfCheck(context: ActivityContext, feeling: Feeling, note: String? = nil) {
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        updateAssessment(context: context, feeling: feeling)
        let record = recordSelfCheck(note: note)
        guard feeling != .unwell else { return }

        let submittedSettings = settings
        isSelfChecking = true
        let id = selfCheckID
        selfCheckTask = Task { [weak self] in
            guard let self else { return }
            let read = await refreshLocal()
            guard id == selfCheckID, !Task.isCancelled else { return }
            isSelfChecking = false
            selfCheckTask = nil
            if read {
                let updated = snapshot
                updateSelfCheck(id: record.id) {
                    $0.score = updated.score
                    $0.morningBase = updated.morningBase
                    $0.intradayDelta = updated.score == nil ? nil : updated.intradayDelta
                }
                let note = submittedSettings == settings ? record.note : nil
                requestAdvice(recordID: record.id, userNote: note)
            }
        }
    }

    func saveAdvisorSettings(baseURL: String, model: String, key: String, allow: Bool, allowUserInput: Bool) throws {
        let baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = try AdvisorSettings.endpoint(for: baseURL)
        guard !model.isEmpty else { throw AdvisorSettingsError.emptyModel }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = AdvisorSettings(baseURL: baseURL, model: model, allowsSending: allow,
                                      allowsSendingUserInput: allowUserInput)
        let encoded = try JSONEncoder().encode(updated)
        if !key.isEmpty { try AdvisorKeychain.save(key, for: endpoint) }
        if updated != settings || !key.isEmpty { cancelAdvice() }
        clearDecision()
        defaults.set(encoded, forKey: "advisorSettings")
        settings = updated
        refreshAdvisorKeyStatus()
    }

    func removeKey(for baseURL: String) throws {
        let endpoint = try AdvisorSettings.endpoint(for: baseURL)
        try AdvisorKeychain.remove(for: endpoint)
        if endpoint == (try? AdvisorSettings.endpoint(for: settings.baseURL)) { cancelAdvice() }
        clearDecision()
        refreshAdvisorKeyStatus()
    }

    func askDecision(_ question: String) {
        let question = DecisionPrompt.normalizedQuestion(question)
        guard !question.isEmpty else { return }
        clearDecision()
        guard mockProfile == nil, SafetyGuardrail.alert(for: snapshot.feeling) == nil, snapshot.score != nil,
              settings.allowsSending, settings.allowsSendingUserInput,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }

        let provider: DeepSeekDirectProvider
        do {
            guard let configured = try settings.provider() else {
                hasAdvisorKey = false
                return
            }
            provider = configured
        } catch {
            decisionState = .failed(error.localizedDescription)
            return
        }

        let id = decisionID
        let input = snapshot
        let consent = AdvisorConsent(granted: settings.allowsSending)
        let allowsSendingUserInput = settings.allowsSendingUserInput
        decisionSnapshot = input
        decisionState = .loading(question: question)
        decisionTask = Task { [weak self] in
            let result: Result<DecisionAdvice, Error>
            do {
                result = .success(try await DecisionService.evaluate(input, question: question, provider: provider,
                                                                    consent: consent, allowsSendingUserInput: allowsSendingUserInput))
            } catch {
                result = .failure(error)
            }
            guard let self, decisionID == id, !Task.isCancelled else { return }
            decisionTask = nil
            guard canApplyDecision(from: input, to: snapshot), UIApplication.shared.isProtectedDataAvailable else {
                clearDecision()
                return
            }
            switch result {
            case .success(let advice):
                decisionState = .loaded(question: question, advice: advice)
            case .failure(let error):
                decisionState = .failed((error as? DecisionError)?.localizedDescription ?? requestMessage(for: error))
            }
        }
    }

    func clearDecision() {
        decisionTask?.cancel()
        decisionTask = nil
        decisionID = UUID()
        decisionSnapshot = nil
        decisionState = .idle
    }

    private func refreshAdvisorKeyStatus() {
        let endpoint = try? AdvisorSettings.endpoint(for: settings.baseURL)
        hasAdvisorKey = endpoint.flatMap { try? AdvisorKeychain.read(for: $0) } != nil
        if !hasAdvisorKey, decisionSnapshot != nil { clearDecision() }
    }

    private func refreshAfterObservation() async {
        if let active = healthTask {
            // An update may have arrived after an in-flight query took its snapshot.
            _ = await active.value
        }
        guard canRefreshInBackground else { return }
        _ = await refreshLocal()
    }

    private func refreshLocal() async -> Bool {
        if let healthTask { return await healthTask.value }
        let id = UUID()
        healthTaskID = id
        let task = Task { [weak self] in
            guard let self else { return false }
            let success = await loadAndAssess(id: id)
            if healthTaskID == id { healthTask = nil }
            return success
        }
        healthTask = task
        return await task.value
    }

    private func loadAndAssess(id: UUID) async -> Bool {
        guard healthTaskID == id, !Task.isCancelled else { return false }
        let now = Date()
        let calendar = Calendar.current
        let result: HealthData
        if let profile = mockProfile {
            result = MockHealthDataSource.load(profile, at: now, calendar: calendar)
        } else {
            loadHistoryIfNeeded()
            if historyNeedsSave { saveHistory(at: now) }
            guard health.isAvailable else { healthStatus = .unavailable; return false }
            guard defaults.bool(forKey: "didRequestHealthAccess") else {
                if healthStatus != .failed { healthStatus = .needsPermission }
                return false
            }
            guard UIApplication.shared.isProtectedDataAvailable else {
                healthStatus = .protectedData
                clearDecision()
                updateAssessment(context: snapshot.context, feeling: snapshot.feeling, at: now, calendar: calendar)
                return false
            }
            if lastReadAt == nil { healthStatus = .reading }
            healthProfile = health.readProfile(at: now, calendar: calendar)
            let profile = profilePreferences.profile(using: healthProfile)
            if profile != userProfile {
                userProfile = profile
                baselineDay = nil
                cancelAdvice()
                updateAssessment(context: snapshot.context, feeling: snapshot.feeling, at: now, calendar: calendar)
            }
            do {
                result = try await health.load(at: now, calendar: calendar, schedule: profile.sleepSchedule)
            } catch {
                guard healthTaskID == id, !Task.isCancelled else { return false }
                healthStatus = (error as? HealthReadError) == .protectedData ? .protectedData : .failed
                updateAssessment(context: snapshot.context, feeling: snapshot.feeling, at: now, calendar: calendar)
                return false
            }
        }
        guard healthTaskID == id, !Task.isCancelled else { return false }
        data = result
        baselineDay = nil
        lastReadAt = Date()
        failedMetrics = result.failedMetrics
        healthStatus = .ready
        updateAssessment(context: snapshot.context, feeling: snapshot.feeling, at: now, calendar: calendar)
        updateTrend(at: now, calendar: calendar)
        return true
    }

    private func updateTrend(at now: Date, calendar: Calendar) {
        if mockProfile != nil {
            updateMockTrend(at: now, calendar: calendar)
        } else {
            if let record = DailyAssessment(snapshot: snapshot, at: now) {
                history.recordDaily(record, calendar: calendar)
                historyNeedsSave = true
            }
            if historyNeedsSave { saveHistory(at: now) }
        }
    }

    private func updateAssessment(context: ActivityContext, feeling: Feeling,
                                  at now: Date = Date(), calendar: Calendar = .current) {
        let day = calendar.startOfDay(for: now)
        if baselineDay != day {
            baseline = PersonalBaselineEngine().build(history: data.samples, profile: userProfile, at: now, calendar: calendar)
            baselineDay = day
        }
        let sleep = data.latestSleep(at: now)
        let updated = LocalVitalityEngine.assess(
            AssessmentInput(samples: data.samples, sleepStages: sleep?.stages, context: context, feeling: feeling,
                            mainSleep: sleep?.interval),
            baseline: baseline, profile: userProfile, at: now, calendar: calendar
        )
        if let advisedSnapshot, !canApplyAdvice(from: advisedSnapshot, to: updated) { cancelAdvice() }
        if let decisionSnapshot, !canApplyDecision(from: decisionSnapshot, to: updated) { clearDecision() }
        self.sleep = sleep
        snapshot = updated
    }

    private func canApplyAdvice(from original: VitalitySnapshot, to current: VitalitySnapshot) -> Bool {
        original.context == current.context && original.feeling == current.feeling && current.feeling != .unwell
            && AdviceReference(current).matchesAdvice(AdviceReference(original))
            && original.evidence.filter { $0.influence > 0 }.allSatisfy { old in
                current.evidence.contains {
                    $0.metric == old.metric && $0.dimension == old.dimension
                        && $0.influence > 0 && $0.freshness == old.freshness
                }
            }
    }

    private func canApplyDecision(from original: VitalitySnapshot, to current: VitalitySnapshot) -> Bool {
        Calendar.current.isDate(original.assessedAt, inSameDayAs: current.assessedAt)
            && original.subscores == current.subscores
            && original.nightGate.activeMetrics == current.nightGate.activeMetrics
            && canApplyAdvice(from: original, to: current)
            && original.evidence.filter { $0.influence > 0 }.allSatisfy { old in
                current.evidence.contains {
                    $0.metric == old.metric && $0.dimension == old.dimension
                        && $0.influence > 0 && $0.sampledAt == old.sampledAt
                }
            }
    }

    private func requestAdvice(recordID: UUID? = nil, userNote: String? = nil) {
        let explicit = recordID != nil
        guard mockProfile == nil, snapshot.feeling != .unwell, snapshot.score != nil,
              settings.allowsSending, adviceTask == nil, explicit || historyLoaded,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        let now = Date(), calendar = Calendar.current
        let reference = AdviceReference(snapshot)
        let morningSample = snapshot.evidence.filter { $0.freshness == .overnight }.compactMap(\.sampledAt).max()
        let isMorning = (4..<12).contains(calendar.component(.hour, from: now))
        let hasMorningRequest = history.lastMorningAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        let morning = !explicit && isMorning && !hasMorningRequest && (morningSample.map {
            $0 > (history.lastMorningSample ?? .distantPast)
        } ?? false)
        if !explicit && !morning {
            guard let previous = history.lastRequestReference else {
                history.lastRequestReference = reference
                saveHistory(at: now)
                return
            }
            let elapsed = now.timeIntervalSince(history.lastRequestAt ?? .distantPast)
            guard elapsed >= 3600, reference.hasChanged(from: previous) else { return }
        }
        let provider: DeepSeekDirectProvider
        do {
            guard let configured = try settings.provider() else {
                adviceStatus = .local("请在设置中填写此服务的 API Key。")
                return
            }
            provider = configured
        } catch {
            adviceStatus = .local((error as? AdvisorSettingsError)?.errorDescription)
            return
        }

        let id = UUID()
        adviceID = id
        let input = snapshot
        advisedSnapshot = input
        let consent = AdvisorConsent(granted: settings.allowsSending)
        let permittedNote = settings.allowsSendingUserInput ? userNote : nil
        let recentChecks = AdvisorSummary.hasScoreFeelingMismatch(score: input.score, feeling: input.feeling)
            ? recentCheckSummaries(excluding: recordID, at: now, calendar: calendar) : nil
        cloudAdvice = nil
        adviceStatus = .loading
        history.lastRequestAt = now
        history.lastRequestReference = reference
        if morning {
            history.lastMorningAt = now
            history.lastMorningSample = morningSample
        }
        saveHistory(at: now)
        adviceTask = Task { [weak self] in
            let result = await AdvisorService.evaluate(input, provider: provider, consent: consent,
                                                       userNote: permittedNote, recentChecks: recentChecks)
            guard let self, adviceID == id, !Task.isCancelled else { return }
            adviceTask = nil
            guard canApplyAdvice(from: input, to: snapshot) else { cancelAdvice(); return }
            switch result.source {
            case .local:
                adviceStatus = .local(nil)
            case .provider:
                if let recordID, let tags = result.advice.extractedTags {
                    updateSelfCheck(id: recordID) { $0.tags = tags }
                }
                cloudAdvice = result.advice
                adviceStatus = .remote
            case .invalidResponse:
                adviceStatus = .local("DeepSeek 返回的解读格式有误。")
            case .requestFailed(let error):
                adviceStatus = .local(requestMessage(for: error))
            }
        }
    }

    private func requestMessage(for error: Error) -> String {
        if let error = error as? DeepSeekError, let message = error.errorDescription { return message }
        switch (error as? URLError)?.code {
        case .timedOut: return "DeepSeek 请求超时。"
        case .notConnectedToInternet, .networkConnectionLost: return "网络连接不可用。"
        default: return "暂时连不上 DeepSeek。"
        }
    }

    private func cancelAdvice() {
        adviceTask?.cancel()
        adviceTask = nil
        adviceID = UUID()
        advisedSnapshot = nil
        cloudAdvice = nil
        adviceStatus = .local(nil)
    }

    private func cancelSelfCheck() {
        selfCheckTask?.cancel()
        selfCheckTask = nil
        selfCheckID = UUID()
        isSelfChecking = false
    }

    private func recordSelfCheck(note: String?) -> SelfCheckRecord {
        let now = Date()
        let note = note.flatMap { text in
            let limited = String(text.prefix(SelfCheckNote.characterLimit))
            return limited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : limited
        }
        let record = SelfCheckRecord(id: UUID(), date: now, context: snapshot.context, feeling: snapshot.feeling,
                                     score: snapshot.score, note: note, morningBase: snapshot.morningBase,
                                     intradayDelta: snapshot.score == nil ? nil : snapshot.intradayDelta)
        if mockProfile == nil {
            loadHistoryIfNeeded()
            history.checks.append(record)
            saveHistory(at: now)
        } else {
            mockHistory.checks.append(record)
        }
        return record
    }

    private func updateSelfCheck(id: UUID, update: (inout SelfCheckRecord) -> Void) {
        if mockProfile != nil {
            if let index = mockHistory.checks.firstIndex(where: { $0.id == id }) {
                update(&mockHistory.checks[index])
            }
        } else if let index = history.checks.firstIndex(where: { $0.id == id }) {
            update(&history.checks[index])
            saveHistory(at: Date())
        }
    }

    private func recentCheckSummaries(excluding id: UUID?, at now: Date, calendar: Calendar) -> [RecentCheckSummary] {
        let today = calendar.startOfDay(for: now)
        return Array(history.checks.sorted { $0.date > $1.date }.lazy.compactMap { record -> RecentCheckSummary? in
            guard record.id != id, record.date <= now,
                  let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: record.date), to: today).day,
                  (0..<7).contains(days) else { return nil }
            return .init(daysAgo: days, context: record.context, feeling: record.feeling, score: record.score,
                         tags: record.tags ?? [])
        }.prefix(14))
    }

    private func loadHistoryIfNeeded() {
        guard !historyLoaded, UIApplication.shared.isProtectedDataAvailable else { return }
        do {
            var saved = try historyFile.load()
            saved.checks.append(contentsOf: history.checks)
            for day in history.daily { saved.recordDaily(day, calendar: .current) }
            history = saved
            history.trim(at: Date(), calendar: .current)
            historyLoaded = true
            historyIssue = false
            if historyNeedsSave { saveHistory(at: Date()) }
        } catch {
            historyIssue = true
        }
    }

    private func saveHistory(at date: Date) {
        historyNeedsSave = true
        guard historyLoaded, UIApplication.shared.isProtectedDataAvailable else { return }
        history.trim(at: date, calendar: .current)
        do {
            try historyFile.save(history)
            historyNeedsSave = false
            historyIssue = false
        } catch {
            historyIssue = true
        }
    }

    private func updateMockTrend(at now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        mockHistory.daily = (0..<14).reversed().compactMap { index in
            guard let date = calendar.date(byAdding: .day, value: -index, to: today),
                  let afternoon = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: date) else { return nil }
            let sampledAt = index == 0 ? now : afternoon
            let baseline = PersonalBaselineEngine().build(history: data.samples, profile: userProfile,
                                                           at: sampledAt, calendar: calendar)
            let result = LocalVitalityEngine.assess(AssessmentInput(samples: data.samples, mainSleep: data.latestSleep(at: sampledAt)?.interval),
                                                    baseline: baseline,
                                                    profile: userProfile, at: sampledAt, calendar: calendar)
            return DailyAssessment(snapshot: result, at: sampledAt)
        }
    }
}
