import XCTest
@testable import AreyouokCore

final class PerformanceTests: XCTestCase {
    private let samples = Metric.allCases.map {
        let night = $0 != .heartRate
        let spec = PopulationReference.spec(for: $0, period: night ? .night : .daytime, profile: .default)
        return Fixture.sample($0, spec.center ?? 34.5, night: night)
    }

    func testThirtyDayBaselinePerformance() {
        let history = (1...30).flatMap { day in
            samples.map { MetricSample($0.metric, $0.value, at: Fixture.now.addingTimeInterval(-Double(day) * 86400),
                                       period: $0.period) }
        }
        let engine = PersonalBaselineEngine(windowDays: 30)
        measure {
            for _ in 0..<100 {
                let baseline = engine.build(history: history, at: Fixture.now, calendar: Fixture.calendar)
                XCTAssertEqual(baseline.entry(for: .heartRate).days, 30)
            }
        }
    }

    func testLocalAssessmentPerformance() {
        let baseline = Fixture.baseline()
        let input = AssessmentInput(samples: samples)
        measure {
            for _ in 0..<1000 {
                let snapshot = LocalVitalityEngine.assess(input, baseline: baseline, at: Fixture.now, calendar: Fixture.calendar)
                XCTAssertEqual(snapshot.score, 84)
            }
        }
    }
}
