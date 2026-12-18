public enum SafetyGuardrail {
    public static var disclaimer: String { disclaimer(in: .zhHans) }

    public static func disclaimer(in language: AppLanguage) -> String {
        language.text("活力评估仅供日常参考，不能用于医疗诊断。")
    }

    public static func alert(for feeling: Feeling, language: AppLanguage = .zhHans) -> VitalityAdvice? {
        guard feeling == .unwell else { return nil }
        return .init(headline: language.text("停止活动，先到安全的地方休息"),
                     summary: language.text("你报告了明显不适。请优先照顾当下的感受。"),
                     actionAdvice: [language.text("暂停运动或工作。"), language.text("如果症状严重、持续或加重，请及时寻求医疗帮助。")],
                     keyDrivers: [language.text("你选择了明显不适")], cautionLevel: .safetyAlert,
                     dataConfidenceNote: language.text("即使读数正常，明显不适也应优先处理。"))
    }
}
