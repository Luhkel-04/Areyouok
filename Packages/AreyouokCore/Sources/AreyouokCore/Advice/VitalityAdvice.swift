import Foundation

public enum CautionLevel: String, Codable, Sendable { case normal, paceDown, restNow, safetyAlert }

public struct VitalityAdvice: Codable, Equatable, Sendable {
    public let headline: String
    public let summary: String
    public let actionAdvice: [String]
    public let keyDrivers: [String]
    public let cautionLevel: CautionLevel
    public let dataConfidenceNote: String
    public internal(set) var extractedTags: [String]?
    public internal(set) var mismatchInsight: String?
}

extension VitalityAdvice {
    private struct TagValue: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            text = try? value.decode(String.self)
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        headline = try values.decode(String.self, forKey: .headline)
        summary = try values.decode(String.self, forKey: .summary)
        actionAdvice = try values.decode([String].self, forKey: .actionAdvice)
        keyDrivers = try values.decode([String].self, forKey: .keyDrivers)
        cautionLevel = try values.decode(CautionLevel.self, forKey: .cautionLevel)
        dataConfidenceNote = try values.decode(String.self, forKey: .dataConfidenceNote)

        let candidates = (try? values.decode([TagValue].self, forKey: .extractedTags)) ?? []
        var tags: [String] = []
        for candidate in candidates {
            guard let tag = candidate.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tag.isEmpty, (tag.count <= 8 || SelfCheckNote.canonicalTag(tag) != nil), !tag.contains(where: \.isNewline), !tags.contains(tag) else { continue }
            tags.append(tag)
            if tags.count == 3 { break }
        }
        extractedTags = tags.isEmpty ? nil : tags
        let insight = (try? values.decode(String.self, forKey: .mismatchInsight))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        mismatchInsight = insight.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) }
    }
}

public enum LocalAdvisor {
    public static func advice(for snapshot: VitalitySnapshot, language: AppLanguage = .zhHans) -> VitalityAdvice {
        if let alert = SafetyGuardrail.alert(for: snapshot.feeling, language: language) { return alert }
        if snapshot.feeling == .unreported { return sensorSummary(snapshot, language: language) }
        let recovering = (snapshot.workoutLoad?.daytimePenalty ?? 0) > 0
        let caution: CautionLevel
        switch snapshot.level {
        case .rest: caution = .restNow
        case .moderate, nil: caution = .paceDown
        case .peak, .good: caution = snapshot.feeling == .tired || recovering ? .paceDown : .normal
        }
        let headline: String
        let action: String
        switch caution {
        case .restNow, .safetyAlert: (headline, action) = (language.text("先休息一下"), language.text("暂停手头的活动，休息后再自查。"))
        case .paceDown: (headline, action) = (language.text("放缓节奏"), language.text("降低活动强度，留意自己的感受。"))
        case .normal: (headline, action) = (language.text("按平常节奏活动"), language.text("随时留意体感变化。"))
        }
        let note: String
        if snapshot.score == nil { note = language.text("数据不足，暂时无法估分。") }
        else if snapshot.isLowConfidence { note = language.text("夜间及睡眠依据不足，分数置信度较低。") }
        else if !snapshot.hasIntradayEvidence {
            note = language.text("依据昨夜、日级或较早的样本，当前状态仍需结合体感。")
        } else if snapshot.subscores[.nightVitals] == nil || snapshot.subscores[.sleep] == nil {
            note = language.text("晨间依据有缺项，已按可用样本估分。")
        }
        else { note = language.text("结果依据本次可用样本。") }
        let summary = recovering ? language.text("近期运动仍在恢复期。%@", note) : note
        let actions = recovering && caution == .paceDown ? [language.text("留出恢复时间，先做轻松活动。")] : [action]
        return .init(headline: snapshot.score == nil ? language.text("数据不足") : headline, summary: summary,
                     actionAdvice: actions, keyDrivers: snapshot.keyDrivers.map { $0.metric.label(in: language) },
                     cautionLevel: caution, dataConfidenceNote: note)
    }

    // With no subjective report, render only facts from the current local snapshot.
    static func sensorSummary(_ snapshot: VitalitySnapshot, focus: Dimension? = nil, language: AppLanguage = .zhHans) -> VitalityAdvice {
        let title: String
        if let focus, let subscore = snapshot.presentationValue(for: focus) {
            let name: String
            switch focus {
            case .nightVitals: name = language.text("夜间体征")
            case .daytime: name = language.text("日内状态")
            case .sleep: name = language.text("睡眠恢复")
            }
            let value = Int(subscore.rounded())
            let weight = snapshot.effectiveWeights[focus, default: 0].formatted(.percent.locale(language.locale).precision(.fractionLength(0)))
            title = language.text("%@ %@ 分 · 权重 %@", name, value, weight)
        } else {
            title = snapshot.score == nil ? language.text("数据不足") : language.text("本次活力评分")
        }
        let note = snapshot.isLowConfidence ? language.text("夜间及睡眠依据不足，尚未填写本次体感。") : language.text("尚未填写本次体感。")
        let recovering = (snapshot.workoutLoad?.daytimePenalty ?? 0) > 0
        let summary = recovering ? language.text("近期运动仍有残余负荷。%@", note) : note
        let action = recovering ? language.text("可先放缓活动，留意体感。") : language.text("可以在即时自查中记录感受。")
        return .init(headline: title, summary: summary, actionAdvice: [action],
                     keyDrivers: snapshot.keyDrivers.map { $0.metric.label(in: language) }, cautionLevel: recovering ? .paceDown : .normal,
                     dataConfidenceNote: note)
    }
}

private extension Metric {
    func label(in language: AppLanguage) -> String {
        switch self {
        case .sleepMinutes: return language.text("睡眠时长")
        case .awakeMinutes: return language.text("夜间觉醒")
        case .restingHeartRate: return language.text("静息心率")
        case .respiratoryRate: return language.text("呼吸频率")
        case .oxygenPercent: return language.text("血氧")
        case .wristTemperature: return language.text("睡眠手腕温度")
        case .heartRate: return language.text("心率")
        case .hrvSDNN: return "HRV · SDNN"
        case .hrvRMSSD: return "HRV · RMSSD"
        }
    }
}
