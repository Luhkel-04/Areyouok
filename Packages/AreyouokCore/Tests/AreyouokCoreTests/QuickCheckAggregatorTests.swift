import Foundation
import XCTest
@testable import AreyouokCore

final class QuickCheckAggregatorTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1000)
    func summary(_ points: [(Int, Double)], seconds: Int = 30) -> QuickCheckSummary? {
        QuickCheckAggregator.summarize(points.map { (start.addingTimeInterval(Double($0.0)), $0.1) },
                                       in: DateInterval(start: start, duration: Double(seconds)))
    }

    func testSortedUniqueMeasurementsAndActualSampleDate() throws {
        let result = try XCTUnwrap(summary([(22, 66), (12, 68), (0, 70), (0, 70), (31, 280), (-1, 300)]))
        XCTAssertEqual(result.sampledAt, start.addingTimeInterval(22))
        XCTAssertEqual(result.meanBPM, 68)
        XCTAssertEqual(result.peakBPM, 70)
        XCTAssertEqual(result.changeBPM, -4)
        XCTAssertEqual(result.standardDeviationBPM, sqrt(8.0 / 3), accuracy: 0.00001)
    }

    func testInsufficientCoverageOrInvalidSamples() {
        XCTAssertNil(summary([]))
        XCTAssertNil(summary([(0, 0), (8, .nan), (12, .infinity), (15, 351), (20, 70)]))
        XCTAssertNil(summary([(0, 70), (0, 70), (30, 70)]))
        XCTAssertNil(summary([(0, 70), (8, 70), (14, 70)]))
        XCTAssertNil(summary([(0, 70), (10, 70), (29, 70)], seconds: 60))
        XCTAssertNotNil(summary([(0, 70), (10, 70), (30, 70)], seconds: 60))
    }

    func testIsolatedSpikeIncludingEdgesAndSustainedChange() {
        for points in [[(0, 230.0), (5, 75), (15, 75), (30, 75)],
                       [(0, 75.0), (8, 75), (15, 230), (30, 75)],
                       [(0, 75.0), (8, 75), (15, 75), (30, 230)]] {
            XCTAssertEqual(summary(points)?.peakBPM, 75)
        }
        XCTAssertEqual(summary([(0, 70), (8, 70), (15, 100), (30, 100)])?.changeBPM, 30)
    }

    func testConstantMaximumAccepted() {
        let result = summary([(0, 350), (8, 350), (15, 350)])
        XCTAssertEqual(result?.meanBPM, 350)
        XCTAssertEqual(result?.standardDeviationBPM, 0)
    }
}
