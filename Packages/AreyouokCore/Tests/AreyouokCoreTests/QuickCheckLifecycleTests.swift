import XCTest
@testable import AreyouokCore

final class QuickCheckLifecycleTests: XCTestCase {
    func testNormalFinishAndLateCallbacks() throws {
        var flow = QuickCheckLifecycle()
        let id = try XCTUnwrap(flow.begin())
        XCTAssertNil(flow.begin())
        XCTAssertFalse(flow.stop(id, cancelled: false))
        XCTAssertTrue(flow.run(id))
        XCTAssertTrue(flow.stop(id, cancelled: false))
        flow.released(id, failed: false)
        XCTAssertEqual(flow.phase, .completed)
        let retry = try XCTUnwrap(flow.begin())
        XCTAssertFalse(flow.stop(id, cancelled: true))
        flow.released(id, failed: true)
        XCTAssertEqual(flow.id, retry)
    }

    func testInterruptAtEveryStage() throws {
        for stage in [QuickCheckLifecycle.Phase.preparing, .running, .finishing] {
            var flow = QuickCheckLifecycle()
            let id = try XCTUnwrap(flow.begin())
            if stage != .preparing { XCTAssertTrue(flow.run(id)) }
            if stage == .finishing { XCTAssertTrue(flow.stop(id, cancelled: false)) }
            XCTAssertTrue(flow.stop(id, cancelled: true))
            XCTAssertFalse(flow.stop(id, cancelled: true))
            flow.released(id, failed: true)
            XCTAssertEqual(flow.phase, .failed)
            XCTAssertNil(flow.id)
            XCTAssertNotNil(flow.begin())
        }
    }

    func testCancelReturnsToIdle() throws {
        var flow = QuickCheckLifecycle()
        let id = try XCTUnwrap(flow.begin())
        XCTAssertTrue(flow.stop(id, cancelled: true))
        flow.released(id, failed: false)
        XCTAssertEqual(flow.phase, .idle)
    }
}
