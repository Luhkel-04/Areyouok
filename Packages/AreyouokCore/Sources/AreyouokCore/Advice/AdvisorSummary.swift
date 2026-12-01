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
    public let morningBase: Double?
    public let intradayDelta: Double
    public let nightGateActive: Bool
    public let intradayPositiveCapped: Bool
    public let isLowConfidence: Bool
    public let subscores: [String: Double]
    public let evidence: [Evidence]
    public let context: ActivityContext
    public let feeling: Feeling
    public let quickCheck: Check?

    public init(_ snapshot: VitalitySnapshot) {
        score = snapshot.score
        morningBase = snapshot.morningBase
        intradayDelta = snapshot.intradayDelta
        nightGateActive = snapshot.nightGate.isActive
        intradayPositiveCapped = snapshot.intradayPositiveCapped
        isLowConfidence = snapshot.isLowConfidence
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
                         freshness: Freshness.daytimeLevel(age: age),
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
            体感尚未填写。只从 subscores 的可用维度中选一项；evidence 有有效日内依据时也可选 daytime。
            只返回 JSON 对象 {"focus":"维度名"}，维度可为 sleep、nightVitals 或 daytime。
            \(json)
            """
        }
        return """
        结合体感、场景、相对个人基线的偏差与数据距今分钟数，用简短中文解读。保留本地分数。
        missing 表示缺失，overnight 表示夜间汇总，daily 表示日级静息心率，stale 表示较旧。缺分时说明数据不足。
        当前分由 morningBase 加上有符号的 intradayDelta 后取整并限制到 0–100。subscores 只含晨间子分。
        nightGateActive 为真时正向修正最多 6 分；intradayPositiveCapped 表示这次加分实际受到上限限制。
        isLowConfidence 表示晨间数据缺失，底盘是临时参考值。门控是评分规则，不能据此作出诊断。
        日间与夜间 HRV 均优先 RMSSD，其次 SDNN。分别使用各自的对数基线。
        isBuildingBaseline 为 true 表示个人历史不足，偏离度仍在估计中。
        feeling 为 unwell 时必须给出 safetyAlert，提示停止活动、休息、必要时就医，禁止建议继续高强度运动。
        \(SafetyGuardrail.disclaimer)
        只返回 JSON 对象。headline、summary、dataConfidenceNote 为字符串，
        actionAdvice、keyDrivers 为字符串数组，cautionLevel 取 normal、paceDown、restNow 或 safetyAlert。
        \(json)
        """
    }
}
