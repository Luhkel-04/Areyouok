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

    enum AssistantRequest: Hashable {
        case metricsAnalysis, shortTerm, longTerm(days: Int)
    }

    enum AssistantState {
        case idle, loading, loaded(AIInboxRecord.Payload), failed(String)
    }

    enum TrendReviewStatus {
        case idle, loading, failed(String)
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

    private(set) var language: AppLanguage

    func setLanguage(_ selection: AppLanguage) {
        guard selection != language else { return }
        language = selection
        defaults.set(selection.rawValue, forKey: "appLanguage")
        clearDecision()
        cancelAssistantRequests()
        cancelTrendReviews()
        cancelAdvice()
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
    private(set) var needsAdditionalHealthAccess = false
    private(set) var isSelfChecking = false
    @ObservationIgnored private let connectivity = ConnectivitySession()
    @ObservationIgnored private var publishedState: PhoneState?
    @ObservationIgnored private var syncedAssessment: SyncedAssessment?
    @ObservationIgnored private var isHandlingSyncRequest = false
    @ObservationIgnored private var syncedHeadline: SyncedHeadline?
    @ObservationIgnored private var mockCheck: SyncedSelfCheck?
    private var cloudAdvice: VitalityAdvice?
    private var history = AssessmentHistory()
    private var mockHistory = AssessmentHistory()
    private var assistantStates: [AssistantRequest: AssistantState] = [:]
    @ObservationIgnored private var assistantTasks: [AssistantRequest: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var assistantSnapshots: [AssistantRequest: VitalitySnapshot] = [:]
    private var trendReviewStatuses: [Int: TrendReviewStatus] = [:]

    private struct CurveKey: Hashable {
        let item: MetricCurveItem
        let granularity: MetricCurveGranularity
    }

    private(set) var curveRevision = UUID()
    @ObservationIgnored private var curves: [CurveKey: (bucket: Date, calendar: Calendar, points: [MetricSeriesPoint])] = [:]
    @ObservationIgnored private let health = HealthKitDataSource()
    @ObservationIgnored private let historyFile = AssessmentHistoryStore()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var healthProfile = UserProfile.default
    @ObservationIgnored private var healthAge: Int?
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
    @ObservationIgnored private var trendReviewTasks: [Int: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var selfCheckTask: Task<Void, Never>?
    @ObservationIgnored private var selfCheckID = UUID()
    @ObservationIgnored private var observationTask: Task<Void, Never>?

    init() {
        language = UserDefaults.standard.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .zhHans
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

    func startWatchSync() {
        loadHistoryIfNeeded()
        updateAssessment()
        connectivity.receive = { [weak self] in self?.receiveWatchEvent($0) ?? false }
        connectivity.ready = { [weak self] in self?.publishPhoneState(force: true) }
        connectivity.activate()
    }

    private func publishPhoneState(force: Bool = false) {
        guard historyLoaded, !historyNeedsSave else { return }
        let now = Date(), calendar = Calendar.current
        let currentCheck = history.currentCheck
        let check = currentCheck.map { current in
            let recordedAt = history.checks.first(where: { $0.id == current.stamp.eventID })?.date ?? now
            let stamp = SyncStamp(eventID: current.stamp.eventID, timestamp: min(current.stamp.timestamp, recordedAt, now))
            return SyncedSelfCheck(stamp: stamp, context: current.context, feeling: current.feeling)
        }
        let checkOrderingTime = currentCheck.flatMap { $0.stamp.timestamp == check?.stamp.timestamp ? nil : $0.stamp.timestamp }
        let assessment = mockProfile == nil ? syncedAssessment : nil
        // A history save can publish before the new check has been scored.
        if mockProfile == nil, assessment?.matches(check) != true { return }
        let advice = mockProfile == nil && settings.allowsSending ? syncedHeadline : nil
        let recent = TrendReviewWindow(days: 7, records: history.daily, at: now, calendar: calendar)
        let daily = recent.records.compactMap { SyncedDailyScore(date: $0.date, score: $0.score) }
        let checks = history.checks.sorted { $0.date > $1.date }.prefix(14).map(SyncedCheckRecord.init)
        let review = mockProfile == nil && settings.allowsSending && check?.feeling != .unwell
            ? history.trendReviews?[7].flatMap { review in
                (review.language ?? .zhHans) == .zhHans ? SyncedTrendReview(review.insight) : nil
            } : nil
        let state = PhoneState(profile: userProfile, check: check, advice: advice,
                               history: SyncedHistory(daily: daily, checks: checks, review: review),
                               assessment: assessment, baseline: assessment == nil ? nil : baseline,
                               checkOrderingTime: checkOrderingTime)
        guard force || state != publishedState else { return }
        if connectivity.publish(SyncPayload(.phone(state))) { publishedState = state }
    }

    private func receiveWatchEvent(_ payload: SyncPayload) -> Bool {
        let now = Date()
        guard SyncPayload.accepts(payload.stamp.timestamp, relativeTo: now) else { return false }
        if case .requestSync = payload.body {
            guard mockProfile == nil, UIApplication.shared.isProtectedDataAvailable else { return false }
            if !isHandlingSyncRequest {
                isHandlingSyncRequest = true
                Task { [weak self] in
                    guard let self else { return }
                    defer { isHandlingSyncRequest = false }
                    connectivity.readApplicationContext()
                    let read = await refreshLocal()
                    guard mockProfile == nil, UIApplication.shared.isProtectedDataAvailable else { return }
                    if !read { updateAssessment() }
                    publishPhoneState(force: true)
                }
            }
            return true
        }
        loadHistoryIfNeeded()
        if case .watch(let state) = payload.body {
            // A context carries two independent events. Process both even if one is already saved.
            let results = state.events.map { applyWatchEvent($0, at: now, fromContext: true) }
            resumeWatchSelfCheck()
            return results.allSatisfy { $0 }
        }
        return applyWatchEvent(payload, at: now, fromContext: false)
    }

    private func applyWatchEvent(_ payload: SyncPayload, at now: Date, fromContext: Bool) -> Bool {
        guard SyncPayload.accepts(payload.stamp.timestamp, relativeTo: now) else { return false }
        let localDate = min(payload.stamp.timestamp, now)
        switch payload.body {
        case .selfCheck(let context, let feeling):
            let check = SyncedSelfCheck(stamp: payload.stamp, context: context, feeling: feeling)
            let alreadyRecorded = history.checks.contains { $0.id == check.stamp.eventID }
            // A locked cold start cannot establish which normal report is current.
            // The outbox retries on unlock. An alert can still take effect in memory.
            guard historyLoaded || feeling == .unwell else { return false }
            let isCurrent = !alreadyRecorded && check.supersedes(history.currentCheck)
            if isCurrent {
                let wasUnwell = history.currentCheck?.feeling == .unwell
                historyNeedsSave = true
                history.currentCheck = check
                history.pendingWatchCheckID = feeling == .unwell ? nil : check.stamp.eventID
                if mockProfile == nil || feeling == .unwell || wasUnwell {
                    cancelSelfCheck()
                    cancelAdvice()
                    clearDecision()
                    if feeling == .unwell { cancelTrendReviews() }
                    updateAssessment(at: mockProfile == nil ? now : snapshot.assessedAt)
                }
            }
            if !alreadyRecorded {
                // A delayed check has no contemporaneous phone assessment.
                let recent = now.timeIntervalSince(localDate) <= SyncPayload.clockTolerance
                let measured = isCurrent && recent && mockProfile == nil ? snapshot : nil
                let record = SelfCheckRecord(id: check.stamp.eventID, date: localDate,
                                             context: context, feeling: feeling, score: measured?.score,
                                             sleepScore: measured?.subscores[.sleep],
                                             nightVitalsScore: measured?.subscores[.nightVitals],
                                             daytimeScore: measured?.subscores[.daytime], scoringModel: .adaptiveThreeDimension)
                history.checks.append(record)
                saveHistory(at: now)
            } else if isCurrent || historyNeedsSave { saveHistory(at: now) }
            if !fromContext { resumeWatchSelfCheck() }
        case .quickCheck(let summary):
            let event = SyncedQuickCheck(stamp: payload.stamp, summary: summary)
            guard historyLoaded, let clipped = event.summaryForScoring(at: now) else { return false }
            if event.supersedes(previousSampledAt: history.quickCheckOriginalSampledAt ?? history.latestQuickCheck?.sampledAt,
                                previousStamp: history.quickCheckStamp) {
                history.latestQuickCheck = clipped
                history.quickCheckStamp = payload.stamp
                history.quickCheckOriginalSampledAt = summary.sampledAt
                saveHistory(at: now, publish: false)
                if mockProfile == nil {
                    updateAssessment(at: now)
                    if now.timeIntervalSince(clipped.sampledAt) < 4 * 3600 {
                        updateTrend(at: now, calendar: .current)
                        refreshAfterWatchDetection(at: now)
                    }
                }
            }
            if historyNeedsSave { saveHistory(at: now) }
        default: return false
        }
        publishPhoneState()
        return historyLoaded && !historyNeedsSave
    }

    private func refreshAfterWatchDetection(at now: Date) {
        let hasToday = lastReadAt.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false
        let needsRead = canRefreshInBackground && !hasToday && UIApplication.shared.isProtectedDataAvailable
        // Let a self-check in the same application context take priority.
        Task { [weak self] in
            guard let self, mockProfile == nil else { return }
            if needsRead {
                _ = await refreshLocal()
            }
            if !isSelfChecking { requestAdvice() }
            publishPhoneState()
        }
    }

    private func resumeWatchSelfCheck() {
        guard mockProfile == nil, !isSelfChecking, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable, let id = history.pendingWatchCheckID,
              history.currentCheck?.stamp.eventID == id, snapshot.feeling != .unwell,
              let record = history.checks.first(where: { $0.id == id }) else { return }
        refreshSubmittedCheck(record, fromWatch: true)
    }

    var advice: VitalityAdvice {
        SafetyGuardrail.alert(for: snapshot.feeling, language: language) ?? cloudAdvice ?? LocalAdvisor.advice(for: snapshot, language: language)
    }

    var decisionUnavailableMessage: String? {
        if mockProfile == .pitchDemo { return nil }
        if mockProfile != nil { return language.ui("请前往设置关闭模拟数据。") }
        if !settings.allowsSending || !settings.allowsSendingUserInput { return language.ui("请前往设置开启两项 AI 发送授权。") }
        if !hasAdvisorKey { return language.ui("请前往设置填写 API Key。") }
        return nil
    }

    var trendReviewUnavailableMessage: String? {
        if mockProfile != nil { return language.ui("模拟数据仅用于本机预览，关闭后可复盘实际记录。") }
        if !settings.allowsSending { return TrendError.consentRequired.message(in: language) }
        if !hasAdvisorKey { return language.ui("请前往设置填写 API Key。") }
        return nil
    }

    var canRefreshInBackground: Bool {
        mockProfile == nil && health.isAvailable && defaults.bool(forKey: "didRequestHealthAccess")
    }

    var daily: [DailyAssessment] { mockProfile == nil ? history.daily : mockHistory.daily }
    var selfChecks: [SelfCheckRecord] {
        (mockProfile == nil ? history.checks : mockHistory.checks).sorted { $0.date > $1.date }
    }

    func savedCustomContext() -> String? {
        if mockProfile == nil { loadHistoryIfNeeded() }
        guard let latest = selfChecks.first, latest.context == snapshot.context else { return nil }
        return latest.context.normalizedCustomContext(latest.customContext)
    }

    func trendWindow(days: Int) -> TrendReviewWindow {
        TrendReviewWindow(days: days, records: daily, at: Date(), calendar: .current)
    }

    func cachedTrendReview(for days: Int) -> CachedTrendReview? {
        guard mockProfile == nil, SafetyGuardrail.alert(for: snapshot.feeling, language: language) == nil else { return nil }
        return history.trendReviews?[days]
    }

    func trendReviewStatus(for days: Int) -> TrendReviewStatus {
        trendReviewStatuses[days] ?? .idle
    }

    var todayActiveEnergy: Double? {
        let day = Calendar.current.startOfDay(for: snapshot.assessedAt)
        let today = DateInterval(start: day, end: snapshot.assessedAt)
        let values = data.activityBuckets.compactMap { bucket -> Double? in
            guard bucket.activeEnergyKcal > 0, let overlap = bucket.interval.intersection(with: today),
                  overlap.duration > 0 else { return nil }
            return bucket.activeEnergyKcal * overlap.duration / bucket.interval.duration
        }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    func loadCurveSeries(for item: MetricCurveItem, granularity: MetricCurveGranularity) async throws -> [MetricSeriesPoint] {
        guard item.granularities.contains(granularity) else { return [] }
        let now = mockProfile == nil ? Date() : snapshot.assessedAt
        let calendar = Calendar.current
        let key = CurveKey(item: item, granularity: granularity)
        guard let bucket = calendar.dateInterval(of: granularity.component, for: now)?.start else { return [] }
        if mockProfile == nil {
            guard health.isAvailable, defaults.bool(forKey: "didRequestHealthAccess") else { throw HealthReadError.unavailable }
            guard UIApplication.shared.isProtectedDataAvailable else { throw HealthReadError.protectedData }
        }
        if let cached = curves[key], cached.bucket == bucket, cached.calendar == calendar { return cached.points }
        let revision = curveRevision
        let points: [MetricSeriesPoint]
        if let mockProfile {
            points = await MockHealthDataSource.readCurveSeries(for: item, granularity: granularity, profile: mockProfile,
                                                                at: now, calendar: calendar)
        } else {
            points = try await health.readCurveSeries(for: item, granularity: granularity, profile: userProfile,
                                                      at: now, calendar: calendar)
        }
        try Task.checkCancellation()
        guard revision == curveRevision else { throw CancellationError() }
        curves[key] = (bucket, calendar, points)
        return points
    }

    private func invalidateCurves() {
        curves.removeAll()
        curveRevision = UUID()
    }

    func updateFreshness() {
        guard lastReadAt != nil || history.latestQuickCheck != nil else { return }
        // Mock profiles describe an instant so a fixture remains reproducible while inspecting it.
        guard mockProfile == nil else { return }
        updateAssessment()
    }

    func refreshForeground() async {
        loadHistoryIfNeeded()
        if historyNeedsSave { saveHistory(at: Date()) }
        connectivity.readApplicationContext()
        updateAssessment()
        refreshAdvisorKeyStatus()
        resumeWatchSelfCheck()
        async let localRead = refreshLocal()
        if mockProfile == nil, defaults.bool(forKey: "didRequestHealthAccess") {
            let shouldRequest = await health.needsAdditionalAuthorization()
            if mockProfile == nil, !Task.isCancelled { needsAdditionalHealthAccess = shouldRequest }
        }
        let read = await localRead
        if !read { invalidateCurves() }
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
        invalidateCurves()
        isRequestingHealthAccess = true
        defer { isRequestingHealthAccess = false }
        do {
            try await health.requestAccess()
            defaults.set(true, forKey: "didRequestHealthAccess")
            backgroundDelivery = nil
            startObservingIfNeeded()
            if let healthTask { _ = await healthTask.value }
            await refreshForeground()
        } catch {
            if mockProfile == nil, healthStatus != .ready { healthStatus = .failed }
        }
    }

    func setMockProfile(_ profile: MockProfile?) async {
        guard mockProfile != profile else { return }
        invalidateCurves()
        healthTask?.cancel()
        healthTask = nil
        healthTaskID = UUID()
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        cancelTrendReviews()
        cancelAssistantRequests()
        mockProfile = profile
        defaults.set(profile?.rawValue, forKey: "mockProfile")
        mockHistory = AssessmentHistory()
        mockCheck = nil
        data = HealthData()
        baselineDay = nil
        sleep = nil
        failedMetrics = []
        needsAdditionalHealthAccess = false
        lastReadAt = nil
        updateAssessment()
        if profile == nil { startObservingIfNeeded() }
        await refreshForeground()
    }

    func updateProfile(_ preferences: ProfilePreferences) {
        guard preferences != profilePreferences,
              let encoded = try? JSONEncoder().encode(preferences) else { return }
        invalidateCurves()
        defaults.set(encoded, forKey: "profilePreferences")
        let scheduleChanged = preferences.sleepSchedule != profilePreferences.sleepSchedule
        profilePreferences = preferences
        userProfile = preferences.profile(using: healthProfile)
        history.syncedPreferences = SyncedPreferences(userProfile)
        saveHistory(at: Date(), publish: false)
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
        cancelAssistantRequests()
        baselineDay = nil
        updateAssessment(at: now, calendar: calendar)
        updateTrend(at: now, calendar: calendar)
        if scheduleChanged && canRefreshInBackground {
            Task { [weak self] in _ = await self?.refreshLocal() }
        }
    }

    func reportUnwell() {
        let check = SyncedSelfCheck(context: snapshot.context, feeling: .unwell)
        if mockProfile == nil {
            loadHistoryIfNeeded()
            history.currentCheck = check
            history.pendingWatchCheckID = nil
            saveHistory(at: Date())
        } else { mockCheck = check }
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        cancelTrendReviews()
        updateAssessment()
    }

    func runSelfCheck(context: ActivityContext, feeling: Feeling, note: String? = nil, customContext: String? = nil) {
        cancelSelfCheck()
        cancelAdvice()
        clearDecision()
        if snapshot.feeling == .unwell && feeling == .unreported { return }
        let check = SyncedSelfCheck(context: context, feeling: feeling)
        if mockProfile == nil {
            loadHistoryIfNeeded()
            history.currentCheck = check
            history.pendingWatchCheckID = nil
        } else { mockCheck = check }
        updateAssessment()
        let record = recordSelfCheck(check: check, note: note, customContext: customContext)
        guard snapshot.feeling != .unwell else {
            cancelTrendReviews()
            return
        }

        refreshSubmittedCheck(record)
    }

    private func refreshSubmittedCheck(_ record: SelfCheckRecord, fromWatch: Bool = false) {
        let submittedSettings = settings
        isSelfChecking = true
        let id = selfCheckID
        selfCheckTask = Task { [weak self] in
            guard let self else { return }
            let read = await refreshLocal()
            guard id == selfCheckID, !Task.isCancelled else { return }
            isSelfChecking = false
            selfCheckTask = nil
            if read || (mockProfile == nil && snapshot.quickCheck != nil) || (fromWatch && snapshot.score != nil) {
                let updated = snapshot
                if fromWatch { history.pendingWatchCheckID = nil }
                // A delayed upload cannot reconstruct a past assessment from today's measurements.
                let recent = Date().timeIntervalSince(record.date) <= SyncPayload.clockTolerance
                if !fromWatch || recent {
                    updateSelfCheck(id: record.id) {
                        $0.score = updated.score
                        $0.sleepScore = updated.subscores[.sleep]
                        $0.nightVitalsScore = updated.subscores[.nightVitals]
                        $0.daytimeScore = updated.subscores[.daytime]
                    }
                } else {
                    saveHistory(at: Date())
                    requestAdvice()
                    return
                }
                let canSendSubmittedInput = submittedSettings == settings
                requestAdvice(recordID: record.id, userNote: canSendSubmittedInput ? record.note : nil,
                              customContext: canSendSubmittedInput ? record.customContext : nil)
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
        if updated != settings || !key.isEmpty {
            cancelSelfCheck()
            cancelAssistantRequests()
            cancelAdvice()
            cancelTrendReviews()
        }
        clearDecision()
        defaults.set(encoded, forKey: "advisorSettings")
        settings = updated
        publishPhoneState()
        refreshAdvisorKeyStatus()
    }

    func removeKey(for baseURL: String) throws {
        let endpoint = try AdvisorSettings.endpoint(for: baseURL)
        try AdvisorKeychain.remove(for: endpoint)
        cancelAssistantRequests()
        cancelTrendReviews()
        if endpoint == (try? AdvisorSettings.endpoint(for: settings.baseURL)) { cancelAdvice() }
        clearDecision()
        refreshAdvisorKeyStatus()
    }

    func askDecision(_ question: String) {
        let language = self.language
        let question = DecisionPrompt.normalizedQuestion(question)
        guard !question.isEmpty else { return }
        clearDecision()
        guard SafetyGuardrail.alert(for: snapshot.feeling, language: language) == nil, snapshot.score != nil,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }

        let input = snapshot
        let evaluate: () async throws -> DecisionAdvice
        if mockProfile == .pitchDemo {
            evaluate = {
                try await Task.sleep(for: .milliseconds(400))
                return DecisionAdvice(verdict: .modify,
                                      reason: language.ui("昨晚只睡了 5 个半小时，夜间 HRV 低于个人基线，近期运动还有轻度残余负荷。今天先缓一缓，跳过 10 公里配速跑。"),
                                      suggestion: language.ui("中午改为 20 分钟轻松恢复跑，或做些拉伸。今晚早点睡，给身体留足恢复时间。"),
                                      cautionLevel: .paceDown)
            }
        } else {
            guard mockProfile == nil, settings.allowsSending, settings.allowsSendingUserInput else { return }
            do {
                guard let provider = try settings.provider() else {
                    hasAdvisorKey = false
                    return
                }
                let consent = AdvisorConsent(granted: settings.allowsSending)
                let allowsInput = settings.allowsSendingUserInput
                evaluate = {
                    try await DecisionService.evaluate(input, question: question, provider: provider,
                                                       consent: consent, allowsSendingUserInput: allowsInput, language: language)
                }
            } catch {
                decisionState = .failed(requestMessage(for: error))
                return
            }
        }

        let id = decisionID
        decisionSnapshot = input
        decisionState = .loading(question: question)
        decisionTask = Task { [weak self] in
            let result: Result<DecisionAdvice, Error>
            do {
                result = .success(try await evaluate())
            } catch {
                result = .failure(error)
            }
            guard let self, language == self.language, decisionID == id, !Task.isCancelled else { return }
            decisionTask = nil
            guard canApplyDecision(from: input, to: snapshot), UIApplication.shared.isProtectedDataAvailable else {
                clearDecision()
                return
            }
            switch result {
            case .success(let advice):
                decisionState = .loaded(question: question, advice: advice)
                addInboxRecord(.init(scoreAtCreation: input.score, payload: .decision(question: question, advice: advice), language: language))
            case .failure(let error):
                decisionState = .failed((error as? DecisionError)?.message(in: language) ?? requestMessage(for: error))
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

    var aiInboxRecords: [AIInboxRecord] {
        (mockProfile == nil ? history.aiInbox : mockHistory.aiInbox) ?? []
    }

    func toggleInboxStar(id: UUID) {
        editInbox { records in
            if let index = records.firstIndex(where: { $0.id == id }) {
                records[index].isStarred.toggle()
            }
        }
    }

    func deleteInboxRecord(id: UUID) {
        editInbox { $0.removeAll { $0.id == id } }
    }

    private func addInboxRecord(_ record: AIInboxRecord) {
        editInbox { records in
            guard !records.contains(where: { $0.id == record.id }) else { return }
            records.insert(record, at: 0)
        }
    }

    private func editInbox(_ edit: (inout [AIInboxRecord]) -> Void) {
        if mockProfile == nil { loadHistoryIfNeeded() }
        var records = aiInboxRecords
        edit(&records)
        if mockProfile == nil {
            history.aiInbox = records
            saveHistory(at: Date(), publish: false)
        } else {
            mockHistory.aiInbox = records
        }
    }

    var assistantUnavailableMessage: String? {
        if mockProfile != nil { return language.ui("请前往设置关闭模拟数据。") }
        if !settings.allowsSending { return MetricsAnalysisError.consentRequired.message(in: language) }
        if !hasAdvisorKey { return language.ui("请前往设置填写 API Key。") }
        return nil
    }

    var metricsAnalysisState: AssistantState { assistantStates[.metricsAnalysis] ?? .idle }

    func improvementPlanState(for request: AssistantRequest) -> AssistantState {
        assistantStates[request] ?? .idle
    }

    func generate(_ request: AssistantRequest) {
        let language = self.language
        guard assistantTasks[request] == nil, assistantUnavailableMessage == nil, snapshot.score != nil,
              SafetyGuardrail.alert(for: snapshot.feeling, language: language) == nil,
              UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable else { return }

        let provider: DeepSeekDirectProvider
        do {
            guard let configured = try settings.provider() else {
                refreshAdvisorKeyStatus()
                return
            }
            provider = configured
        } catch {
            assistantStates[request] = .failed(requestMessage(for: error))
            return
        }

        let trend: TrendSummary?
        if case .longTerm(let days) = request {
            loadHistoryIfNeeded()
            trend = trendWindow(days: days).summary(checks: selfChecks, language: language)
        } else { trend = nil }

        let id = UUID()
        let input = snapshot
        let consent = AdvisorConsent(granted: settings.allowsSending)
        assistantSnapshots[request] = input
        assistantStates[request] = .loading
        let task = Task { [weak self] in
            let result: Result<AIInboxRecord.Payload, Error>
            do {
                switch request {
                case .metricsAnalysis:
                    let analysis = try await MetricsAnalysisService.evaluate(input, provider: provider, consent: consent, language: language)
                    result = .success(.metricsAnalysis(result: analysis))
                case .shortTerm, .longTerm:
                    let horizon: ImprovementPlanHorizon = request == .shortTerm ? .shortTerm : .longTerm
                    let plan = try await ImprovementPlanService.evaluate(input, horizon: horizon, trend: trend,
                                                                         provider: provider, consent: consent, language: language)
                    result = .success(.improvementPlan(plan: plan, windowDays: trend?.windowDays))
                }
            } catch {
                result = .failure(error)
            }
            guard let self, language == self.language, assistantTasks[request]?.id == id, !Task.isCancelled else { return }
            assistantTasks[request] = nil
            guard assistantUnavailableMessage == nil, canApplyDecision(from: input, to: snapshot),
                  UIApplication.shared.isProtectedDataAvailable else {
                cancel(request)
                return
            }
            switch result {
            case .success(let payload):
                assistantStates[request] = .loaded(payload)
                addInboxRecord(.init(scoreAtCreation: input.score, payload: payload, language: language))
            case .failure(let error):
                assistantStates[request] = .failed((error as? MetricsAnalysisError)?.message(in: language)
                    ?? (error as? ImprovementPlanError)?.message(in: language) ?? requestMessage(for: error))
            }
        }
        assistantTasks[request] = (id, task)
    }

    func cancel(_ request: AssistantRequest) {
        assistantTasks.removeValue(forKey: request)?.task.cancel()
        assistantStates[request] = nil
        assistantSnapshots[request] = nil
    }

    private func cancelAssistantRequests() {
        for request in assistantTasks.values { request.task.cancel() }
        assistantTasks.removeAll()
        assistantStates.removeAll()
        assistantSnapshots.removeAll()
    }

    func generateTrendReview(days: Int) {
        let language = self.language
        guard days == 7 || days == 14, trendReviewTasks[days] == nil, mockProfile == nil,
              SafetyGuardrail.alert(for: snapshot.feeling, language: language) == nil, settings.allowsSending,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }

        loadHistoryIfNeeded()
        let window = trendWindow(days: days)
        guard window.records.count >= TrendSummary.minimumDays, let latestDate = window.records.last?.date else { return }

        let provider: DeepSeekDirectProvider
        do {
            guard let configured = try settings.provider() else {
                hasAdvisorKey = false
                return
            }
            provider = configured
        } catch {
            trendReviewStatuses[days] = .failed(requestMessage(for: error))
            return
        }

        let id = UUID()
        let summary = window.summary(checks: selfChecks, language: language)
        let consent = AdvisorConsent(granted: settings.allowsSending)
        trendReviewStatuses[days] = .loading
        let task = Task { [weak self] in
            let result: Result<TrendInsight, Error>
            do {
                result = .success(try await TrendService.evaluate(summary, provider: provider, consent: consent, language: language))
            } catch {
                result = .failure(error)
            }
            guard let self, language == self.language, trendReviewTasks[days]?.id == id, !Task.isCancelled else { return }
            trendReviewTasks[days] = nil
            trendReviewStatuses[days] = nil
            guard mockProfile == nil, SafetyGuardrail.alert(for: snapshot.feeling, language: language) == nil, settings.allowsSending,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            switch result {
            case .success(let insight):
                let now = Date()
                let review = CachedTrendReview(windowDays: days, generatedAt: now, latestDailyDate: latestDate, insight: insight, language: language)
                var reviews = history.trendReviews ?? [:]
                reviews[days] = review
                history.trendReviews = reviews
                saveHistory(at: now)
            case .failure(let error):
                trendReviewStatuses[days] = .failed((error as? TrendError)?.message(in: language) ?? requestMessage(for: error))
            }
        }
        trendReviewTasks[days] = (id, task)
    }

    private func cancelTrendReviews() {
        for request in trendReviewTasks.values { request.task.cancel() }
        trendReviewTasks.removeAll()
        trendReviewStatuses.removeAll()
    }

    private func refreshAdvisorKeyStatus() {
        let endpoint = try? AdvisorSettings.endpoint(for: settings.baseURL)
        hasAdvisorKey = endpoint.flatMap { try? AdvisorKeychain.read(for: $0) } != nil
        if !hasAdvisorKey, !assistantStates.isEmpty { cancelAssistantRequests() }
        if !hasAdvisorKey, advisedSnapshot != nil { cancelAdvice() }
        if !hasAdvisorKey, mockProfile != .pitchDemo, decisionSnapshot != nil { clearDecision() }
        if !hasAdvisorKey, !trendReviewTasks.isEmpty { cancelTrendReviews() }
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
        let calendar = Calendar.current
        let date = Date()
        let now = mockProfile?.assessmentTime(on: date, calendar: calendar) ?? date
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
                cancelAssistantRequests()
                clearDecision()
                cancelTrendReviews()
                updateAssessment(at: now, calendar: calendar)
                return false
            }
            if lastReadAt == nil { healthStatus = .reading }
            let demographics = health.readProfile(at: now, calendar: calendar)
            healthProfile = demographics.profile
            healthAge = demographics.age
            let profile = profilePreferences.profile(using: healthProfile)
            if history.syncedPreferences != SyncedPreferences(profile) {
                history.syncedPreferences = SyncedPreferences(profile)
                historyNeedsSave = true
            }
            if profile != userProfile {
                userProfile = profile
                baselineDay = nil
                cancelAdvice()
                updateAssessment(at: now, calendar: calendar)
            }
            do {
                result = try await health.load(at: now, calendar: calendar, schedule: profile.sleepSchedule)
            } catch {
                guard healthTaskID == id, !Task.isCancelled else { return false }
                healthStatus = (error as? HealthReadError) == .protectedData ? .protectedData : .failed
                updateAssessment(at: Date(), calendar: calendar)
                return false
            }
        }
        guard healthTaskID == id, !Task.isCancelled else { return false }
        data = result
        invalidateCurves()
        baselineDay = nil
        lastReadAt = Date()
        failedMetrics = result.failedMetrics
        healthStatus = .ready
        // A Watch detection can arrive while the HealthKit queries are in flight.
        let assessmentDate = mockProfile == nil ? Date() : now
        updateAssessment(at: assessmentDate, calendar: calendar)
        updateTrend(at: assessmentDate, calendar: calendar)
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

    private var scoringProfile: UserProfile { mockProfile == .pitchDemo ? .default : userProfile }

    private func updateAssessment(at date: Date = Date(), calendar: Calendar = .current) {
        let now = mockProfile?.assessmentTime(on: date, calendar: calendar) ?? date
        let day = calendar.startOfDay(for: now)
        if baselineDay != day {
            baseline = PersonalBaselineEngine().build(history: data.samples, profile: scoringProfile, at: now, calendar: calendar)
            baselineDay = day
        }
        let sleep = data.latestSleep(at: now)
        let check = mockProfile == nil || history.currentCheck?.feeling == .unwell ? history.currentCheck : mockCheck
        let updated = LocalVitalityEngine.assess(
            AssessmentInput(samples: data.samples, sleepStages: sleep?.stages,
                            quickCheck: mockProfile == nil ? history.latestQuickCheck : nil,
                            context: check?.context ?? .other, feeling: check?.feeling ?? .unreported,
                            mainSleep: sleep?.interval, workouts: data.workouts,
                            workoutAge: mockProfile == nil && profilePreferences.ageBand == nil ? healthAge : nil,
                            activityBuckets: data.activityBuckets, dailyBasalEnergyKcal: data.dailyBasalEnergyKcal),
            baseline: baseline, profile: scoringProfile, at: now, calendar: calendar
        )
        self.sleep = sleep
        snapshot = updated
        syncedAssessment = mockProfile == nil
            ? SyncedAssessment(updated, checkID: check?.stamp.eventID, quickCheckID: history.quickCheckStamp?.eventID)
            : nil
        if let advisedSnapshot, !canApplyAdvice(from: advisedSnapshot, to: updated) { cancelAdvice() }
        for (request, input) in assistantSnapshots where !canApplyDecision(from: input, to: updated) {
            cancel(request)
        }
        if let decisionSnapshot, !canApplyDecision(from: decisionSnapshot, to: updated) { clearDecision() }
        publishPhoneState()
    }

    private func canApplyAdvice(from original: VitalitySnapshot, to current: VitalitySnapshot) -> Bool {
        original.context == current.context && original.feeling == current.feeling && current.feeling != .unwell
            && AdviceReference(current).matchesAdvice(AdviceReference(original))
            && original.workoutEvidenceAt == current.workoutEvidenceAt
            && original.workoutLoad?.latestActivityEndedAt == current.workoutLoad?.latestActivityEndedAt
            && original.workoutLoad?.latestActivitySource == current.workoutLoad?.latestActivitySource
            && original.workoutLoad?.level == current.workoutLoad?.level
            && ((original.workoutLoad?.daytimePenalty ?? 0) > 0) == ((current.workoutLoad?.daytimePenalty ?? 0) > 0)
            && original.evidence.filter { $0.influence > 0 }.allSatisfy { old in
                current.evidence.contains {
                    $0.metric == old.metric && $0.dimension == old.dimension
                        && $0.influence > 0 && $0.freshness == old.freshness
                }
            }
    }

    private func canApplyDecision(from original: VitalitySnapshot, to current: VitalitySnapshot) -> Bool {
        Calendar.current.isDate(original.assessedAt, inSameDayAs: current.assessedAt)
            && original.subscores[.nightVitals] == current.subscores[.nightVitals]
            && original.subscores[.sleep] == current.subscores[.sleep]
            && original.nightGate.activeMetrics == current.nightGate.activeMetrics
            && canApplyAdvice(from: original, to: current)
            && original.evidence.filter { $0.influence > 0 }.allSatisfy { old in
                current.evidence.contains {
                    $0.metric == old.metric && $0.dimension == old.dimension
                        && $0.influence > 0 && $0.sampledAt == old.sampledAt
                }
            }
    }

    private func requestAdvice(recordID: UUID? = nil, userNote: String? = nil, customContext: String? = nil) {
        let language = self.language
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
            guard let previous = history.lastRequestReference, previous.scoringModel == reference.scoringModel else {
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
                adviceStatus = .local(language.ui("请在设置中填写此服务的 API Key。"))
                return
            }
            provider = configured
        } catch {
            adviceStatus = .local((error as? AdvisorSettingsError)?.message(in: language))
            return
        }

        let id = UUID()
        adviceID = id
        let input = snapshot
        advisedSnapshot = input
        let consent = AdvisorConsent(granted: settings.allowsSending)
        let allowsSendingUserInput = settings.allowsSendingUserInput
        let recentChecks = AdvisorSummary.hasScoreFeelingMismatch(score: input.score, feeling: input.feeling)
            ? recentCheckSummaries(excluding: recordID, at: now, calendar: calendar) : nil
        cloudAdvice = nil
        syncedHeadline = nil
        publishPhoneState()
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
                                                       userNote: userNote, recentChecks: recentChecks,
                                                       customContext: customContext, allowsSendingUserInput: allowsSendingUserInput, language: language)
            guard let self, language == self.language, adviceID == id, !Task.isCancelled else { return }
            adviceTask = nil
            guard canApplyAdvice(from: input, to: snapshot) else { cancelAdvice(); return }
            switch result.source {
            case .local:
                adviceStatus = .local(nil)
            case .provider:
                if let recordID, let tags = result.advice.extractedTags {
                    updateSelfCheck(id: recordID) { $0.tags = tags }
                }
                if let recordID {
                    addInboxRecord(.init(id: recordID, scoreAtCreation: input.score, payload: .interpretation(advice: result.advice), language: language))
                }
                cloudAdvice = result.advice
                // Free-form activity names can appear verbatim in a provider headline.
                if language == .zhHans, customContext == nil && userNote == nil {
                    syncedHeadline = SyncedHeadline(advice: result.advice, level: input.level,
                                                    check: history.currentCheck, at: Date())
                }
                publishPhoneState()
                adviceStatus = .remote
            case .invalidResponse:
                adviceStatus = .local(language.ui("DeepSeek 返回的解读格式有误。"))
            case .requestFailed(let error):
                adviceStatus = .local(requestMessage(for: error))
            }
        }
    }

    private func requestMessage(for error: Error) -> String {
        if let error = error as? AdvisorSettingsError, let message = error.message(in: language) { return message }
        if let error = error as? DeepSeekError, let message = error.message(in: language) { return message }
        switch (error as? URLError)?.code {
        case .timedOut: return language.ui("DeepSeek 请求超时。")
        case .notConnectedToInternet, .networkConnectionLost: return language.ui("网络连接不可用。")
        default: return language.ui("暂时连不上 DeepSeek。")
        }
    }

    private func cancelAdvice() {
        adviceTask?.cancel()
        adviceTask = nil
        adviceID = UUID()
        advisedSnapshot = nil
        cloudAdvice = nil
        syncedHeadline = nil
        publishPhoneState()
        adviceStatus = .local(nil)
    }

    private func cancelSelfCheck() {
        selfCheckTask?.cancel()
        selfCheckTask = nil
        selfCheckID = UUID()
        isSelfChecking = false
    }

    private func recordSelfCheck(check: SyncedSelfCheck, note: String?, customContext: String?) -> SelfCheckRecord {
        let now = Date()
        let note = note.flatMap { text in
            let limited = String(text.prefix(SelfCheckNote.characterLimit))
            return limited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : limited
        }
        let record = SelfCheckRecord(id: check.stamp.eventID, date: check.stamp.timestamp, context: check.context, feeling: check.feeling,
                                     score: snapshot.score, customContext: customContext, note: note,
                                     sleepScore: snapshot.subscores[.sleep], nightVitalsScore: snapshot.subscores[.nightVitals],
                                     daytimeScore: snapshot.subscores[.daytime], scoringModel: .adaptiveThreeDimension)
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
                         tags: record.tags ?? [], language: self.language)
        }.prefix(14))
    }

    private func loadHistoryIfNeeded() {
        guard !historyLoaded, UIApplication.shared.isProtectedDataAvailable else { return }
        do {
            var saved = try historyFile.load()
            let ids = Set(saved.checks.map(\.id))
            saved.checks += history.checks.filter { !ids.contains($0.id) }
            if let check = history.currentCheck, check.supersedes(saved.currentCheck) {
                saved.currentCheck = check
                saved.pendingWatchCheckID = history.pendingWatchCheckID
            }
            if let profile = saved.syncedPreferences {
                healthProfile = profile.profile
                userProfile = profilePreferences.profile(using: healthProfile)
                baselineDay = nil
            }
            // A successful manual reply can arrive before a protected file becomes readable.
            if let pending = history.aiInbox {
                let savedIDs = Set((saved.aiInbox ?? []).map(\.id))
                saved.aiInbox = pending.filter { !savedIDs.contains($0.id) } + (saved.aiInbox ?? [])
            }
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

    private func saveHistory(at date: Date, publish: Bool = true) {
        historyNeedsSave = true
        guard historyLoaded, UIApplication.shared.isProtectedDataAvailable else { return }
        history.trim(at: date, calendar: .current)
        do {
            try historyFile.save(history)
            historyNeedsSave = false
            historyIssue = false
            if publish { publishPhoneState() }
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
            let baseline = PersonalBaselineEngine().build(history: data.samples, profile: scoringProfile,
                                                           at: sampledAt, calendar: calendar)
            let result = LocalVitalityEngine.assess(AssessmentInput(samples: data.samples,
                                                                    mainSleep: data.latestSleep(at: sampledAt)?.interval,
                                                                    workouts: data.workouts,
                                                                    activityBuckets: data.activityBuckets,
                                                                    dailyBasalEnergyKcal: data.dailyBasalEnergyKcal),
                                                    baseline: baseline,
                                                    profile: scoringProfile, at: sampledAt, calendar: calendar)
            return DailyAssessment(snapshot: result, at: sampledAt)
        }
    }
}
