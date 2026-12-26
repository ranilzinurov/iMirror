import XCTest
@testable import iMirror

final class WheelTicksTests: XCTestCase {
    func testTicks() {
        var w = WheelTicks()
        XCTAssertEqual(w.consume(5, precise: true, began: true, now: 0), 0)
        XCTAssertEqual(w.consume(4, precise: true, began: false, now: 0.01), 1)
        XCTAssertEqual(w.consume(-1, precise: false, began: true, now: 1), -1)
        XCTAssertEqual(w.consume(1000, precise: true, began: true, now: 2), 4)
    }
    func testResetAndDirection() {
        var w = WheelTicks()
        for (t, d) in [(0.0, 8.0), (0.02, -8.0), (1.0, -3.0)] {
            XCTAssertEqual(w.consume(d, precise: true, began: false, now: t), 0)
        }
    }
    func testPosition() {
        let size = CGSize(width: 400, height: 800)
        XCTAssertEqual(WheelTicks.position(CGPoint(x: 200, y: 800), size: size), [0,0,64,255,127])
        XCTAssertEqual(WheelTicks.position(CGPoint(x: -1, y: 0), size: size), [0,0,0,0,0])
    }
}

extension WheelTicksTests {
    func testWiredWheelPreservesSmallStepsAndDropsExcess() {
        var w = WiredWheel()
        XCTAssertEqual(w.step(30, height: 800, now: 0), 30)
        XCTAssertEqual(w.step(9000, height: 800, now: 0), 34, accuracy: 0.001)
        XCTAssertEqual(w.step(-9000, height: 800, now: 0.01), -10, accuracy: 0.001)
        XCTAssertEqual(w.step(0, height: 800, now: 0.05), 0)
        XCTAssertEqual(w.step(-9000, height: 800, now: 1), -64)
    }

    func testWiredWheelRateIndependentOfEventCount() {
        for count in [10, 100, 1000] {
            var w = WiredWheel()
            var total: CGFloat = 0
            for i in 0...count {
                total += w.step(10000, height: 800, now: 0.2 * Double(i) / Double(count))
            }
            XCTAssertEqual(total, 264, accuracy: 0.001)
        }
    }
}

extension WheelTicksTests {
    func testWheelMotionStartsImmediatelyAndEasesOut() {
        var motion = WheelMotion()
        motion.add(60)
        let steps = (0..<5).compactMap { _ in motion.next() }
        XCTAssertEqual(WheelMotion.interval, 1.0 / 60)
        XCTAssertEqual(steps.count, 5)
        XCTAssertTrue(steps.allSatisfy { $0 > 0 && $0 < 20 })
        XCTAssertLessThan(steps[4], steps[0])
        XCTAssertEqual(steps.reduce(0, +), 60, accuracy: 0.001)
        XCTAssertNil(motion.next())
    }

    func testWheelMotionReversalDropsOldTail() {
        var motion = WheelMotion()
        motion.add(60)
        _ = motion.next()
        motion.add(-15)
        let steps = (0..<5).compactMap { _ in motion.next() }
        XCTAssertTrue(steps.allSatisfy { $0 < 0 })
        XCTAssertEqual(steps.reduce(0, +), -15, accuracy: 0.001)
        XCTAssertNil(motion.next())
    }

    func testWheelMotionOverlappingTicksPreserveBudgetAndBoundTail() {
        var motion = WheelMotion(), limiter = WiredWheel()
        var total: CGFloat = 0
        for tick in 0...120 {
            motion.add(limiter.step(1000, height: 800, now: Double(tick) / 120))
            if tick.isMultiple(of: 2) { total += motion.next() ?? 0 }
        }
        for _ in 0..<4 { total += motion.next() ?? 0 }
        XCTAssertNil(motion.next())
        XCTAssertEqual(total, 1064, accuracy: 0.001)
    }
}
