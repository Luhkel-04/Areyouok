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

    func testGapsOutOfRangeAndExtremeJumpsDoNotContributeDifferences() {
        for (interval, gaps): (Double, Set<Int>) in [(1.4, [40]), (0.2, []), (2.1, []), (1.6, []), (-0.1, [])] {
            let series = beats(alternating + [interval] + alternating, gaps: gaps)
            let segments = HeartbeatRMSSD.segments(series, in: window, wake: Fixture.now)
            XCTAssertEqual(segments.count, 1)
            for segment in segments { XCTAssertEqual(segment.value, 100, accuracy: 0.001) }
        }
    }

    func testShortRunsSurviveButNeitherGapsNorAwakeWindowsSupplyDifferences() {
        let intervals = Array(alternating.prefix(22))
        let interrupted = beats(intervals + [1.0] + intervals, gaps: [22])
        XCTAssertEqual(HeartbeatRMSSD.segments(interrupted, in: window, wake: Fixture.now).first!.value, 100, accuracy: 0.001)
        let clipped = DateInterval(start: start.addingTimeInterval(10), end: start.addingTimeInterval(35))
        XCTAssertEqual(HeartbeatRMSSD.segments(beats(alternating), in: clipped, wake: Fixture.now).first!.value, 100, accuracy: 0.001)
        XCTAssertTrue(HeartbeatRMSSD.segments(beats([0.9, 1.0], gaps: [1]), in: window, wake: Fixture.now).isEmpty)
        let split = DateInterval(start: start.addingTimeInterval(0.8), end: start.addingTimeInterval(3))
        XCTAssertTrue(HeartbeatRMSSD.segments(beats([0.9, 1.0]), in: split, wake: Fixture.now).isEmpty)
        XCTAssertTrue(HeartbeatRMSSD.segments(beats(Array(repeating: 1.0, count: 40)), in: window, wake: Fixture.now).isEmpty)
    }

    func testSustainedRRJumpDoesNotInflateEitherSegment() {
        let slower = alternating.map { $0 + 0.7 }
        let segments = HeartbeatRMSSD.segments(beats(alternating + slower), in: window, wake: Fixture.now)
        XCTAssertEqual(segments.count, 1)
        for segment in segments { XCTAssertEqual(segment.value, 100, accuracy: 0.001) }
    }

    func testShortRecordEveryFiveMinutesFeedsNightScore() throws {
        let startOfDay = Fixture.calendar.startOfDay(for: Fixture.now)
        let night = DateInterval(start: startOfDay, end: startOfDay.addingTimeInterval(6 * 3600))
        var beats: [HeartbeatRMSSD.Beat] = []
        for i in 0..<72 {
            let start = night.start.addingTimeInterval(Double(i * 300))
            beats += [.init(at: start, precededByGap: true),
                      .init(at: start.addingTimeInterval(1), precededByGap: false),
                      .init(at: start.addingTimeInterval(2.06), precededByGap: false)]
        }
        let readings = HeartbeatRMSSD.segments(beats, in: night, wake: night.end)
        XCTAssertEqual(readings.count, 72)
        let fallback = Fixture.sample(.hrvSDNN, 4, night: true)
        let snap = Fixture.assess(readings + [fallback])
        let evidence = try XCTUnwrap(snap.evidence.first { $0.metric == .hrvRMSSD })
        XCTAssertEqual(try XCTUnwrap(evidence.value), 60, accuracy: 0.001)
        XCTAssertEqual(evidence.hrvWindowCount, 72)
        XCTAssertGreaterThan(evidence.scoreChange, 0)
    }
}
