import Foundation

/// The complete allowlist for remote analysis. No free-form input, absolute dates or raw sample streams.
public struct AdvisorSummary: Encodable, Sendable {
    public struct Evidence: Encodable, Sendable {
        public let metric: Metric
        public let dimension: Dimension
        public let freshness: Freshness
        public let minutesAgo: Int?
        public let deviation: Double?
        public let isBuildingBaseline: Bool
    }
    public struct Check: Encodable, Sendable {
        public let minutesAgo: Int
        public let freshness: Freshness
        public let meanBPM, peakBPM, standardDeviationBPM, changeBPM: Double
    }

    public let score: Int?
    public let subscores: [String: Double]
    public let evidence: [Evidence]
    public let context: ActivityContext
    public let feeling: Feeling
    public let quickCheck: Check?

    public init(_ snapshot: VitalitySnapshot) {
        score = snapshot.score
        subscores = Dictionary(uniqueKeysWithValues: snapshot.subscores.map { ($0.key.rawValue, $0.value) })
        context = snapshot.context
        feeling = snapshot.feeling
        let now = snapshot.assessedAt
        func minutes(since date: Date) -> Int {
            Int(min(Double(Int32.max), max(0, now.timeIntervalSince(date) / 60)))
        }
        evidence = snapshot.evidence.map {
            Evidence(metric: $0.metric, dimension: $0.dimension, freshness: $0.freshness,
                     minutesAgo: $0.sampledAt.map(minutes), deviation: $0.deviation,
                     isBuildingBaseline: $0.baseline.isBuilding)
        }
        quickCheck = snapshot.quickCheck.map {
            let age = now.timeIntervalSince($0.sampledAt)
            return Check(minutesAgo: minutes(since: $0.sampledAt),
                         freshness: age <= 300 ? .realtime : (age <= 3600 ? .recent : .stale),
                         meanBPM: $0.meanBPM, peakBPM: $0.peakBPM,
                         standardDeviationBPM: $0.standardDeviationBPM, changeBPM: $0.changeBPM)
        }
    }
}

public enum AdvisorPrompt {
    public static func build(_ summary: AdvisorSummary) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(summary), as: UTF8.self)
        if summary.feeling == .unreported {
            return """
            体感尚未填写。只从 subscores 的可用维度中选出最值得查看的一项。
            只返回 JSON 对象 {"focus":"维度名"}，维度可为 sleep、nightVitals 或 daytime。
            \(json)
            """
        }
        return """
        结合体感、场景、相对个人基线的偏差与数据距今分钟数，用简短中文解读。保留本地分数。
        missing 表示缺失，overnight 表示夜间汇总，daily 表示日级静息心率，stale 表示较旧。缺分时说明数据不足。
        夜间 HRV 优先 RMSSD，其次 SDNN。二者使用各自的对数基线，正偏离可体现恢复较佳。
        isBuildingBaseline 为 true 表示个人历史不足，偏离度仍在估计中。
        feeling 为 unwell 时必须给出 safetyAlert，提示停止活动、休息、必要时就医，禁止建议继续高强度运动。
        \(SafetyGuardrail.disclaimer)
        只返回 JSON 对象。headline、summary、dataConfidenceNote 为字符串，
        actionAdvice、keyDrivers 为字符串数组，cautionLevel 取 normal、paceDown、restNow 或 safetyAlert。
        \(json)
        """
    }
}
