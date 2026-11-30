import XCTest
@testable import AreyouokCore

final class FiveMinuteHRVTests: XCTestCase {
    func testFourteenConsecutiveNightsAgainstSubtractiveEngine() throws {
        // Captured by compiling d16e663 against the same FiveMinuteFixture and calendar.
        let legacy = [78.572435, 100, 75.262309, 100, 73.844216, 100, 100, 100, 100, 100,
                      74.697062, 76.697354, 79.385415, 88.676851]
        let results = FiveMinuteFixture.replay()
        let current = try results.map { try XCTUnwrap($0.subscores[.nightVitals]) }
        XCTAssertEqual(results.count, legacy.count)
        for result in results {
            let item = try XCTUnwrap(result.evidence.first { $0.metric == .hrvRMSSD })
            XCTAssertEqual(item.hrvWindowCount, 96)
            XCTAssertEqual(item.sampleCount, 96)
            XCTAssertEqual(item.baselineDays, 14)
        }
        let steady = current[0..<6]
        XCTAssertEqual(try XCTUnwrap(steady.max()) - XCTUnwrap(steady.min()), 0, accuracy: 0.001)
        XCTAssertGreaterThan(legacy[0..<6].max()! - legacy[0..<6].min()!, 25)
        XCTAssertEqual(legacy[6..<10].min(), legacy[0..<6].max())
        XCTAssertGreaterThan(current[6..<10].min()!, steady.max()! + 10)
        XCTAssertLessThan(current[10..<14].max()!, steady.min()! - 10)
        XCTAssertEqual(results.map(\.score), [84,84,84,84,84,84,95,95,95,95,55,56,58,73])
    }

    func testDenseRecoveryIncreasesHRVShareWithoutCountingSDNNTwice() throws {
        let now = FiveMinuteFixture.wake(0)
        let baseline = PersonalBaselineEngine().build(history: (-14..<0).flatMap(FiveMinuteFixture.night),
                                                       at: now, calendar: FiveMinuteFixture.calendar)
        func score(windows: Int, repeats: Int) throws -> (Double, MetricEvidence) {
            let readings = (0..<windows).flatMap { index in
                let date = now.addingTimeInterval(-Double(index + 1) * 300)
                return Array(repeating: MetricSample(.hrvRMSSD, 70, at: date, period: .night), count: repeats)
            }
            let others: [(Metric, Double)] = [(.heartRate,60), (.restingHeartRate,65), (.respiratoryRate,16),
                                              (.oxygenPercent,97), (.hrvSDNN,2)]
            let data = readings + others.map { MetricSample($0.0, $0.1, at: now, period: .night) }
            let snap = LocalVitalityEngine.assess(.init(samples: data), baseline: baseline, at: now,
                                                  calendar: FiveMinuteFixture.calendar)
            XCTAssertFalse(snap.evidence.contains { $0.dimension == .nightVitals && $0.metric == .hrvSDNN })
            return try (XCTUnwrap(snap.subscores[.nightVitals]), XCTUnwrap(snap.evidence.first { $0.metric == .hrvRMSSD }))
        }
        let sparse = try score(windows: 1, repeats: 1)
        let burst = try score(windows: 1, repeats: 96)
        let dense = try score(windows: 48, repeats: 1)
        XCTAssertEqual(burst.0, sparse.0, accuracy: 1e-9)
        XCTAssertEqual(burst.1.hrvWindowCount, 1)
        XCTAssertGreaterThan(dense.0, sparse.0)
        XCTAssertGreaterThanOrEqual(84 + dense.1.scoreChange, 95)
        XCTAssertLessThanOrEqual(84 + dense.1.scoreChange, 100)
        XCTAssertGreaterThan(dense.1.scoreChange, sparse.1.scoreChange)
    }

    func testBurstyOutlierDoesNotDominateCurrentOrHistoricalLogMedian() throws {
        func night(_ daysAgo: Int) -> [MetricSample] {
            let time = Fixture.now.addingTimeInterval(-Double(daysAgo) * 86400)
            let stable = [40.0, 60.0, 50.0].enumerated().map { i, value in
                MetricSample(.hrvRMSSD, value, at: time.addingTimeInterval(-Double(i + 1) * 300), period: .night)
            }
            return stable + Array(repeating: MetricSample(.hrvRMSSD, 400, at: time, period: .night), count: 80)
        }
        let snap = Fixture.assess(night(0), history: (1...14).flatMap(night))
        let item = try XCTUnwrap(snap.evidence.first { $0.metric == .hrvRMSSD })
        XCTAssertEqual(item.sampleCount, 83)
        XCTAssertEqual(item.hrvWindowCount, 4)
        let expected = sqrt(50 * 60.0)
        XCTAssertEqual(try XCTUnwrap(item.value), expected, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(item.baseline.center), expected, accuracy: 1e-9)
        XCTAssertEqual(snap.score, 84)
    }
}
