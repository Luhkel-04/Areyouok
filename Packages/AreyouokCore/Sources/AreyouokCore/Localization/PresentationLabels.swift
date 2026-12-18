public extension WorkoutLoadLevel {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .none: language.text("无")
        case .light: language.text("偏低")
        case .moderate: language.text("适中")
        case .high: language.text("偏高")
        case .excessive: language.text("很高")
        }
    }
}

public extension WorkoutCategory {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .cardio: language.text("有氧训练")
        case .strength: language.text("力量训练")
        case .hiit: language.text("高强度训练")
        case .mixed: language.text("综合运动")
        case .recovery: language.text("轻量恢复活动")
        }
    }
}

public extension Dimension {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .sleep: language.text("睡眠恢复")
        case .nightVitals: language.text("夜间生命体征")
        case .daytime: language.text("日内状态")
        }
    }
}

public extension Freshness {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .realtime: language.text("实时")
        case .recent: language.text("近期")
        case .stale: language.text("较早")
        case .overnight: language.text("夜间")
        case .daily: language.text("日级记录")
        case .missing: language.text("暂无")
        }
    }
}

public extension MetricEvidence.Impact {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .favorable: language.text("恢复偏佳 · 加分")
        case .neutral: language.text("正常范围内")
        case .mild: language.text("轻度偏离 · 扣分")
        case .marked: language.text("明显偏离 · 扣分")
        case .noBonus: language.text("该方向未计加减分")
        case .unavailable: language.text("依据不足")
        }
    }
}

public extension Metric {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .sleepMinutes: language.text("睡眠时长")
        case .awakeMinutes: language.text("夜间觉醒")
        case .restingHeartRate: language.text("日级静息心率")
        case .respiratoryRate: language.text("呼吸频率")
        case .oxygenPercent: language.text("血氧饱和度")
        case .wristTemperature: language.text("睡眠手腕温度")
        case .heartRate: language.text("心率")
        case .hrvSDNN: "HRV · SDNN"
        case .hrvRMSSD: "HRV · RMSSD"
        }
    }

    func unit(in language: AppLanguage) -> String {
        switch self {
        case .sleepMinutes, .awakeMinutes: language.text("分钟")
        case .restingHeartRate, .heartRate: language.text("次/分钟")
        case .respiratoryRate: language.text("次/分钟")
        case .oxygenPercent: "%"
        case .wristTemperature: "°C"
        case .hrvSDNN, .hrvRMSSD: language.text("毫秒")
        }
    }
}

public extension ActivityContext {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .work: language.text("工作")
        case .fitness: language.text("健身")
        case .outdoors: language.text("户外")
        case .rest: language.text("休息")
        case .other: language.text("其他")
        }
    }
}

public extension Feeling {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .unreported: language.text("尚未填写")
        case .great: language.text("状态绝佳")
        case .normal: language.text("状态正常")
        case .tired: language.text("有点疲惫")
        case .unwell: language.text("明显不适")
        }
    }
}

public extension DecisionVerdict {
    func title(in language: AppLanguage) -> String {
        switch self {
        case .go: language.text("放行")
        case .modify: language.text("建议降强度")
        case .skip: language.text("建议跳过")
        }
    }
}

public extension VitalityLevel {
    func statusWord(in language: AppLanguage) -> String {
        switch self {
        case .peak: language.text("活力充沛")
        case .good: language.text("状态良好")
        case .moderate: language.text("精力一般")
        case .rest: language.text("需要休息")
        }
    }
}
