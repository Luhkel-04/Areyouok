import XCTest
@testable import AreyouokCore

final class SyncEventOrderingTests: XCTestCase {
    func testOldNormalCannotDismissAlertAndLaterCheckCan() {
        let stamp = SyncStamp()
        let alert = SyncedSelfCheck(stamp: stamp, context: .rest, feeling: .unwell)
        let old = SyncedSelfCheck(stamp: .init(timestamp: stamp.timestamp.addingTimeInterval(-5)), context: .work, feeling: .normal)
        let latest = SyncedSelfCheck(stamp: .init(timestamp: stamp.timestamp.addingTimeInterval(5)), context: .work, feeling: .normal)
        XCTAssertFalse(old.supersedes(alert))
        XCTAssertTrue(alert.supersedes(old))
        XCTAssertTrue(latest.supersedes(alert))
        XCTAssertFalse(alert.supersedes(latest))
        let empty = SyncedSelfCheck(stamp: latest.stamp, context: .other, feeling: .unreported)
        XCTAssertFalse(empty.supersedes(alert))
    }

    func testDetectionUsesSampleTimeAndDeduplicatesAcrossDeliveryPaths() throws {
        let time = Date()
        let latest = try XCTUnwrap(QuickCheckSummary(at: time, meanBPM: 75, peakBPM: 80,
                                                     standardDeviationBPM: 2, changeBPM: 1))
        let older = try XCTUnwrap(QuickCheckSummary(at: time.addingTimeInterval(-30), meanBPM: 74, peakBPM: 80,
                                                    standardDeviationBPM: 2, changeBPM: 1))
        let original = SyncStamp(timestamp: time)
        let retry = SyncStamp(eventID: original.eventID, timestamp: time.addingTimeInterval(1))
        let next = SyncStamp(timestamp: time.addingTimeInterval(2))
        XCTAssertTrue(latest.supersedes(nil, stamp: original, previousStamp: nil))
        XCTAssertFalse(latest.supersedes(latest, stamp: retry, previousStamp: original))
        XCTAssertFalse(older.supersedes(latest, stamp: next, previousStamp: original))
        XCTAssertTrue(latest.supersedes(older, stamp: original, previousStamp: next))
        XCTAssertTrue(latest.supersedes(latest, stamp: next, previousStamp: original))
    }

    func testEqualTimeGuardrailThenUUIDAndDuplicateID() throws {
        let now = Date()
        let a = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let b = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let first = SyncedSelfCheck(stamp: .init(eventID: a, timestamp: now), context: .rest, feeling: .normal)
        let second = SyncedSelfCheck(stamp: .init(eventID: b, timestamp: now), context: .work, feeling: .normal)
        let alert = SyncedSelfCheck(stamp: first.stamp, context: .rest, feeling: .unwell)
        XCTAssertTrue(second.supersedes(first))
        XCTAssertTrue(alert.supersedes(second))
        XCTAssertFalse(second.supersedes(alert))
        XCTAssertFalse(first.supersedes(first))
        XCTAssertFalse(alert.supersedes(first))
    }
}
