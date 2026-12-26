import XCTest
@testable import iMirror

final class ScrollBufferTests: XCTestCase {
    func testInvertOnlyVerticalAxis() {
        XCTAssertEqual(ScrollBuffer.localDelta(x: 2, y: -3, invertedBySystem: true), CGVector(dx: 2, dy: 3))
        XCTAssertEqual(ScrollBuffer.localDelta(x: 2, y: -3, invertedBySystem: false), CGVector(dx: -2, dy: -3))
    }

    func testFineMotionAndBurst() {
        let size = CGSize(width: 400, height: 800)
        let fine = CGVector(dx: 0, dy: -40)
        let small = ScrollBuffer.step(fine, size: size)
        XCTAssertEqual(small.motion, fine)
        XCTAssertTrue((40...45).contains(small.ms))
        let big = ScrollBuffer.step(CGVector(dx: -600, dy: 1200), size: size)
        XCTAssertLessThan(big.motion.dy, 208)
        XCTAssertGreaterThan(big.motion.dy, 80)
        XCTAssertEqual(big.motion.dy, -2 * big.motion.dx)
        XCTAssertEqual(big.ms, 55)
    }

    func testEarlyDispatchAndNoise() {
        var b = ScrollBuffer()
        b.add(CGVector(dx: 1, dy: 2), at: .zero, now: 1)
        XCTAssertNil(b.take(now: 1, busy: false))
        b.add(CGVector(dx: 0, dy: 4), at: .zero, now: 1.01)
        XCTAssertNil(b.take(now: 1.01, busy: false, minimum: 10))
        XCTAssertEqual(b.take(now: 1.01, busy: false)?.1, CGVector(dx: 0, dy: 6))
        XCTAssertNil(b.take(now: 1.02, busy: false))
    }

    func testCoalesceAndReverse() {
        var b = ScrollBuffer()
        b.add(CGVector(dx: 0, dy: 42), at: .zero, now: 1)
        XCTAssertNil(b.take(now: 1.01, busy: true))
        b.add(CGVector(dx: 0, dy: -50), at: .zero, now: 1.03)
        XCTAssertEqual(b.take(now: 1.1, busy: false)?.1.dy, -8)
        XCTAssertNil(b.take(now: 1.11, busy: false))
    }

    func testStaleInputAndRelease() {
        var b = ScrollBuffer()
        b.add(CGVector(dx: 12, dy: 7), at: .zero, now: 1)
        b.add(.zero, at: .zero, now: 1.13)
        XCTAssertNil(b.take(now: 1.14, busy: false))
        b.add(CGVector(dx: 5, dy: 6), at: .zero, now: 2)
        XCTAssertEqual(b.take(now: 2, busy: false)?.1, CGVector(dx: 5, dy: 6))
    }
}
