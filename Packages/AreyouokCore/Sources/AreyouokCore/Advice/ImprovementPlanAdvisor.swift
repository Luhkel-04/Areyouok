import Foundation

public enum ImprovementPlanHorizon: String, Codable, CaseIterable, Sendable {
    case shortTerm, longTerm
}

public struct ImprovementPlan: Codable, Equatable, Sendable {
    public let horizon: ImprovementPlanHorizon
    public let headline: String
    public let diagnosis: String
    public let actionSteps: [String]
    public let focusNote: String
    public let confidenceNote: String
    public let cautionLevel: CautionLevel
}

public enum ImprovementPlanPrompt {
    // For sparse histories the provider can select and order only these local recovery steps.
    fileprivate static let recoverySteps = [
        "接下来留出一段安静的休息时间，休息后再自查。",
        "今天记录一次体感和活动场景，留意休息前后的变化。",
        "今晚按平常作息留出睡眠时间，明早再看恢复情况。",
        "接下来每天在相近时段自查，累计至少 3 天后再回顾。"
    ]

    public static func build(summary: AdvisorSummary, horizon: ImprovementPlanHorizon, trend: TrendSummary?) throws -> String {
        let encoder = JSONEncoder()
        let current = try encoder.encode(summary.withoutUserContext())
        let instructions: String
        switch horizon {
        case .shortTerm:
            instructions = "为未来几小时制定短线恢复步骤，标明先后顺序与适合复查的时机。"
        case .longTerm:
            if let trend, ![7, 14].contains(trend.windowDays) { throw ImprovementPlanError.unsupportedWindow }
            let history = try trend.map { String(decoding: try encoder.encode($0), as: UTF8.self) } ?? "{}"
            let count = trend?.days.count ?? 0
            let sparseRule = count < TrendSummary.minimumDays
                ? "记录不足 3 天。根据当前快照从以下步骤逐字选择 1–3 项填入 actionSteps，按适合的顺序排列：" + recoverySteps.joined(separator: " / ")
                : ""
            instructions = """
            结合本周期 \(count) 个有效日的评分水平，给出可执行的周期安排与回顾频率。
            daysAgo 是相对天数，缺测不可补零。区分三维子分与旧模型的有符号修正，跨版本差异不能归因于身体变化。
            自查白名单标签只作线索。记录少于 3 天时，只给轻量作息、记录和复查步骤，不推断趋势或安排递增训练。
            \(sparseRule)
            历史摘要：\(history)
            """
        }
        return """
        \(instructions)
        内部参考当前活力分、体感和场景、三维子分、生效权重、相对偏离及数据新鲜度。用家常话把每一步说清楚。
        75 为稳态，夜间门控只是评分规则。workoutLoad.relativeRatio 大于 1 表示运动残余负荷高于参考。
        给轻量、安全的建议，严禁建议高强度运动。标题、行动步骤和观察重点只写可以做的轻量替代动作，无需列举高强度项目。不得诊断疾病、承诺恢复或给出用药方案。
        \(SafetyGuardrail.disclaimer)
        只返回 JSON 对象，所有文本非空，actionSteps 为非空字符串数组：
        {"horizon":"\(horizon.rawValue)","headline":"一句话说先做什么","diagnosis":"说说为什么这样安排","actionSteps":["照着就能做的一步"],"focusNote":"做完后留意什么","confidenceNote":"从现有记录还看不准什么","cautionLevel":"normal|paceDown|restNow|safetyAlert"}
        当前摘要：\(String(decoding: current, as: UTF8.self))
        """
    }
}

public protocol ImprovementPlanProvider: Sendable {
    func planResponse(for summary: AdvisorSummary, horizon: ImprovementPlanHorizon, trend: TrendSummary?) async throws -> String
}

public enum ImprovementPlanError: LocalizedError, Equatable {
    case safetyAlert, missingScore, consentRequired, unsupportedWindow, invalidResponse, unsafeAdvice

    public var errorDescription: String? {
        switch self {
        case .safetyAlert: SafetyGuardrail.alert(for: .unwell)?.headline
        case .missingScore: "目前没有足够数据来生成计划。"
        case .consentRequired: "请在「设置」中开启「允许发送健康摘要」。"
        case .unsupportedWindow: "请选择 7 天或 14 天。"
        case .invalidResponse: "DeepSeek 返回的计划格式有误，请重试。"
        case .unsafeAdvice: "这份计划超出了轻量恢复的范围，请重新生成。"
        }
    }
}

public enum ImprovementPlanService {
    public static func evaluate(_ snapshot: VitalitySnapshot, horizon: ImprovementPlanHorizon, trend: TrendSummary? = nil,
                                provider: any ImprovementPlanProvider,
                                consent: any HealthDataPrivacyConsentManager) async throws -> ImprovementPlan {
        try validate(snapshot)
        let history = horizon == .longTerm ? trend : nil
        if let history, ![7, 14].contains(history.windowDays) { throw ImprovementPlanError.unsupportedWindow }
        guard await consent.allowsSendingHealthSummary() else { throw ImprovementPlanError.consentRequired }
        try Task.checkCancellation()
        let reply = try await provider.planResponse(for: AdvisorSummary(snapshot).withoutUserContext(), horizon: horizon, trend: history)
        try Task.checkCancellation()
        return try resolve(reply, for: snapshot, horizon: horizon, trend: history)
    }

    public static func resolve(_ reply: String, for snapshot: VitalitySnapshot, horizon: ImprovementPlanHorizon,
                               trend: TrendSummary? = nil) throws -> ImprovementPlan {
        try validate(snapshot)
        guard let plan = try? JSONDecoder().decode(ImprovementPlan.self, from: advisorJSONData(reply)),
              plan.horizon == horizon else { throw ImprovementPlanError.invalidResponse }
        guard plan.cautionLevel != .safetyAlert else { throw ImprovementPlanError.safetyAlert }
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let steps = plan.actionSteps.map(trimmed)
        guard !steps.isEmpty, (steps + [plan.headline, plan.diagnosis, plan.focusNote, plan.confidenceNote])
            .allSatisfy({ !trimmed($0).isEmpty }) else { throw ImprovementPlanError.invalidResponse }

        let count = trend?.days.count ?? 0
        let sparse = horizon == .longTerm && count < TrendSummary.minimumDays
        if sparse {
            guard steps.count <= 3, Set(steps).count == steps.count, steps.allSatisfy(ImprovementPlanPrompt.recoverySteps.contains) else {
                throw ImprovementPlanError.invalidResponse
            }
            return .init(horizon: horizon, headline: "先建立恢复记录",
                         diagnosis: "目前有 \(count) 天有效记录，尚不足以判断周期变化。", actionSteps: steps,
                         focusNote: "观察休息前后的体感与下一次活力分。",
                         confidenceNote: "有效记录不足 3 天，仅供当前恢复与记录参考。", cautionLevel: plan.cautionLevel)
        }
        // Keep explicit strenuous activities out of instructions, including replies marked "normal".
        let instructions = ([plan.headline, plan.focusNote] + steps).joined(separator: " ").lowercased()
        let strenuous = ["高强度", "剧烈运动", "大重量", "冲刺", "力竭", "hiit", "sprint", "high intensity", "high-intensity"]
        guard !strenuous.contains(where: instructions.contains) else { throw ImprovementPlanError.unsafeAdvice }
        return .init(horizon: horizon, headline: trimmed(plan.headline), diagnosis: trimmed(plan.diagnosis),
                     actionSteps: steps, focusNote: trimmed(plan.focusNote), confidenceNote: trimmed(plan.confidenceNote),
                     cautionLevel: plan.cautionLevel)
    }

    private static func validate(_ snapshot: VitalitySnapshot) throws {
        guard SafetyGuardrail.alert(for: snapshot.feeling) == nil else { throw ImprovementPlanError.safetyAlert }
        guard snapshot.score != nil else { throw ImprovementPlanError.missingScore }
    }
}
