import XCTest
@testable import AreyouokCore

final class WidgetVitalitySnapshotTests: XCTestCase {
    let now = Date()
    func snapshot(feeling: Feeling, pulse: Double? = nil) -> WidgetVitalitySnapshot {
        let baseline = PersonalBaselineEngine().build(history: [], at: now, calendar: .current)
        let samples = pulse.map { [MetricSample(.heartRate, $0, at: now.addingTimeInterval(-30))] } ?? []
        return .init(LocalVitalityEngine.assess(.init(samples: samples, feeling: feeling), baseline: baseline,
                                                at: now, calendar: .current))
    }

    func testMissingAndSafetySurviveExpiryAndRoundTrip() throws {
        XCTAssertEqual(snapshot(feeling: .normal).display(at: now), .missing)
        let alert = snapshot(feeling: .unwell)
        XCTAssertNil(alert.score)
        XCTAssertEqual(alert.display(at: now.addingTimeInterval(90000)), .alert)
        XCTAssertEqual(try JSONDecoder().decode(WidgetVitalitySnapshot.self, from: JSONEncoder().encode(alert)), alert)
    }

    func testFreshScoreExpiryAndAllowlistedFields() throws {
        let value = snapshot(feeling: .normal, pulse: 75)
        XCTAssertEqual(value.sampledAt, now.addingTimeInterval(-30))
        XCTAssertEqual(value.display(at: now), .current)
        XCTAssertEqual(value.display(at: value.expiresAt), .stale)
        var fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["score", "level", "safetyAlert", "shortAdvice", "updatedAt", "sampledAt", "expiresAt"])
        fields["score"] = 0
        fields["level"] = "rest"
        let zero = try JSONDecoder().decode(WidgetVitalitySnapshot.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(zero.display(at: now), .current)
        XCTAssertEqual(zero.score, 0)
    }
}
