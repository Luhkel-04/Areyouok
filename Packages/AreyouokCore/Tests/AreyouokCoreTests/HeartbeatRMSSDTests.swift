import XCTest
@testable import AreyouokCore

final class HeartbeatRMSSDTests: XCTestCase {
    let start = Fixture.now.addingTimeInterval(-3600)
    var window: DateInterval { .init(start: start, end: Fixture.now) }

    func beats(_ intervals: [Double], gaps: Set<Int> = []) -> [HeartbeatRMSSD.Beat] {
        var time = start
        var result = [HeartbeatRMSSD.Beat(at: time, precededByGap: false)]
        for (i, seconds) in intervals.enumerated() {
            time.addTimeInterval(seconds)
            result.append(.init(at: time, precededByGap: gaps.contains(i)))
        }
        return result
    }

    var alternating: [Double] { (0..<40).map { $0.isMultiple(of: 2) ? 0.9 : 1.0 } }

    func testKnownDifferencesAndLastMeasurementTime() throws {
        let series = beats(alternating)
        let segments = HeartbeatRMSSD.segments(series, in: window, wake: Fixture.now)
        XCTAssertEqual(segments.count, 1)
        let segment = try XCTUnwrap(segments.first)
        XCTAssertEqual(segment.value, 100, accuracy: 0.001)
        XCTAssertEqual(segment.sampledAt, series.last?.date)
        XCTAssertEqual(segment.referenceDate, Fixture.now)
        XCTAssertEqual(segment.metric, .hrvRMSSD)
    }

    func testGapsOutOfRangeAndLocalJumpsBreakAdjacency() {
        for (interval, gaps): (Double, Set<Int>) in [(1.0, [40]), (0.2, []), (2.1, []), (1.6, []), (-0.1, [])] {
            let series = beats(alternating + [interval] + alternating, gaps: gaps)
            let segments = HeartbeatRMSSD.segments(series, in: window, wake: Fixture.now)
            XCTAssertEqual(segments.count, 2)
            for segment in segments { XCTAssertEqual(segment.value, 100, accuracy: 0.001) }
        }
    }

    func testShortRunsCannotBeStitchedAcrossGapsOrAwakeWindows() {
        let intervals = Array(alternating.prefix(22))
        let interrupted = beats(intervals + [1.0] + intervals, gaps: [22])
        XCTAssertTrue(HeartbeatRMSSD.segments(interrupted, in: window, wake: Fixture.now).isEmpty)
        let clipped = DateInterval(start: start.addingTimeInterval(10), end: start.addingTimeInterval(35))
        XCTAssertTrue(HeartbeatRMSSD.segments(beats(alternating), in: clipped, wake: Fixture.now).isEmpty)
        XCTAssertTrue(HeartbeatRMSSD.segments(beats(Array(repeating: 1.0, count: 40)), in: window, wake: Fixture.now).isEmpty)
    }

    func testSustainedRRJumpDoesNotInflateEitherSegment() {
        let slower = alternating.map { $0 + 0.7 }
        let segments = HeartbeatRMSSD.segments(beats(alternating + slower), in: window, wake: Fixture.now)
        XCTAssertEqual(segments.count, 2)
        for segment in segments { XCTAssertEqual(segment.value, 100, accuracy: 0.001) }
    }
}
