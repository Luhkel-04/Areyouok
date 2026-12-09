import XCTest
import AreyouokCore

final class HealthCommunicationStyleTests: XCTestCase {
    func testUserFacingLanguageTranslatesInternalTerms() {
        let prompt = HealthCommunicationStyle.systemPrompt
        XCTAssertFalse(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(prompt.contains("给用户的中文严禁出现"))
        let translations = [
            ("HRV", "放松"), ("subscores", "昨晚睡得怎么样"), ("nightGateActive", "别硬撑"),
            ("workoutLoad", "缓过来"), ("isBuildingBaseline", "平时"), ("scoringModel", "不提评分版本")
        ]
        for (field, phrase) in translations {
            let rule = prompt.split(separator: "\n").first { $0.contains(field) }
            XCTAssertTrue(rule?.contains(phrase) == true, "Missing plain-language rule for \(field)")
        }
    }

    func testSafetyAndStructuredReplyRequirements() {
        let prompt = HealthCommunicationStyle.systemPrompt
        for rule in ["不做诊断", "不提病名", "不给用药建议", "不保证恢复", "明显不适先停下休息", "必要时就医",
                     "字段、枚举值和逐字要求", "只返回合法 JSON"] {
            XCTAssertTrue(prompt.contains(rule), rule)
        }
    }
}
