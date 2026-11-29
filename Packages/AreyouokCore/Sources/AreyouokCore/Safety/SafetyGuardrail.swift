public enum SafetyGuardrail {
    public static let disclaimer = "活力评估仅供日常参考，不能用于医疗诊断。"

    public static func alert(for feeling: Feeling) -> VitalityAdvice? {
        guard feeling == .unwell else { return nil }
        return .init(headline: "停止活动，先到安全的地方休息",
                     summary: "你报告了明显不适。请优先照顾当下的感受。",
                     actionAdvice: ["暂停运动或工作。", "如果症状严重、持续或加重，请及时寻求医疗帮助。"],
                     keyDrivers: ["你选择了明显不适"], cautionLevel: .safetyAlert,
                     dataConfidenceNote: "即使读数正常，明显不适也应优先处理。")
    }
}
