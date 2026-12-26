import XCTest
@testable import iMirror

final class MouseReportsTests: XCTestCase {
    let a: [UInt8] = [0, 8, 0, 10, 0]
    let b: [UInt8] = [0, 9, 0, 11, 0]

    func testAppSwitcherUsesSecondButtonAndReleasesOnCancel() {
        var q = MouseReports()
        q.appSwitcher()
        XCTAssertEqual(q.pending.map(\.bytes), [[2,0,0,0], [0,0,0,0]])
        q.sent()
        q.cancel()
        XCTAssertEqual(q.pending, [.up])
        q.sent()
        XCTAssertFalse(q.pressed)
        q.begin(a)
        q.appSwitcher()
        XCTAssertEqual(q.pending, [.aim(a), .down])
    }

    func testHomeUsesThirdButtonAndReleasesEvenOnCancel() {
        var q = MouseReports()
        q.home()
        XCTAssertEqual(q.pending.map(\.bytes), [[4,0,0,0], [0,0,0,0]])
        q.sent()
        q.cancel()
        XCTAssertEqual(q.pending, [.up])
        q.sent()
        XCTAssertFalse(q.pressed)
        q.begin(a)
        q.home()
        XCTAssertEqual(q.pending, [.aim(a), .down])
    }

    func testQuickClickAndDoubleClickKeepEdges() {
        var q = MouseReports()
        q.begin(a)
        q.finish()
        q.begin(b)
        q.finish()
        XCTAssertEqual(q.pending, [.aim(a), .down, .up, .aim(b), .down, .up])
        XCTAssertEqual(q.pending.map(\.bytes), [a, [1,0,0,0], [0,0,0,0], b, [1,0,0,0], [0,0,0,0]])
    }

    func testLiveDragCoalescesOnlyUnsentMoves() {
        var q = MouseReports()
        q.begin(a)
        q.sent()
        q.sent()
        XCTAssertTrue(q.pressed)
        q.move(b)
        XCTAssertEqual(q.pending.first?.bytes, [1,9,0,11,0])
        q.move(a)
        q.finish()
        XCTAssertEqual(q.pending, [.move(b), .move(a), .up])
        q.sent()
        q.sent()
        q.sent()
        XCTAssertFalse(q.pressed)
    }

    func testLongStrokeKeepsEndpointsAndOneRelease() {
        var q = MouseReports()
        q.begin(a)
        for n in 0..<500 { q.move([0, UInt8(truncatingIfNeeded: n), 0, 10, 0]) }
        XCTAssertTrue(q.tracking)
        XCTAssertLessThanOrEqual(q.pending.count, 7)
        XCTAssertEqual(q.pending[2], .move([0,0,0,10,0]))
        XCTAssertEqual(q.pending.last, .move([0,243,0,10,0]))
        q.finish()
        XCTAssertEqual(q.pending.filter { $0 == .up }.count, 1)
    }

    func testPhysicalKeysAndLanguage() {
        XCTAssertEqual(BluetoothKeys.physical(0, shifted: false)?.code, 4)
        XCTAssertEqual(BluetoothKeys.physical(0, shifted: true)?.modifiers, 2)
        XCTAssertEqual(BluetoothKeys.physical(51, shifted: false)?.code, 42)
        XCTAssertNil(BluetoothKeys.physical(255, shifted: false))
        XCTAssertEqual(BluetoothKeys.nextLanguage.modifiers, 1)
        XCTAssertEqual(BluetoothKeys.nextLanguage.code, 44)
    }

    func testCancelBeforePressAndDuringDrag() {
        var q = MouseReports()
        q.begin(b)
        q.sent()
        q.cancel()
        XCTAssertTrue(q.pending.isEmpty)
        q.begin(a)
        q.sent()
        q.sent()
        q.move(b)
        q.cancel()
        q.finish()
        q.move(a)
        XCTAssertEqual(q.pending, [.up])
        q.sent()
        XCTAssertFalse(q.pressed)
        XCTAssertFalse(q.tracking)
    }

    func testLongPressDoesNotReleaseUntilMouseUp() {
        var q = MouseReports()
        q.begin(a)
        q.sent()
        q.sent()
        q.move(a)
        XCTAssertTrue(q.pending.isEmpty)
        XCTAssertTrue(q.pressed)
        q.finish()
        XCTAssertEqual(q.pending, [.up])
    }
}
