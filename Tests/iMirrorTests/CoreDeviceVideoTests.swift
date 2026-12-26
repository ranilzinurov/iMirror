import XCTest
@testable import iMirror

final class CoreDeviceVideoTests: XCTestCase {
    func testStoppingVideoTerminatesHelperAndIgnoresLateSelection() {
        let started = expectation(description: "stream started")
        let stopped = expectation(description: "helper terminated")
        let capture = USBVideoCapture(coreVideo: true)
        capture.makeStream = { id, _ in
            XCTAssertEqual(id, "initial")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sleep")
            task.arguments = ["5"]
            task.terminationHandler = { _ in stopped.fulfill() }
            return task
        }
        var first = true
        capture.readFrame = { channel, pid in
            if first {
                first = false
                started.fulfill()
            }
            return channel.next(from: pid)
        }
        capture.start()
        capture.selectStream("initial")
        wait(for: [started], timeout: 2)
        capture.stop()
        capture.selectStream("late")
        wait(for: [stopped], timeout: 2)
        XCTAssertFalse(capture.hasFrame)
    }

    func testIdleScreenKeepsStream() throws {
        let idle = expectation(description: "same stream after six seconds of silence")
        let capture = USBVideoCapture(coreVideo: true)
        var launches = 0
        capture.makeStream = { _, _ in
            launches += 1
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sleep")
            task.arguments = ["30"]
            return task
        }
        var reads = 0
        capture.readFrame = { channel, pid in
            reads += 1
            if reads == 1 {
                var pixel: CVPixelBuffer?
                CVPixelBufferCreate(nil, 16, 32, kCVPixelFormatType_32BGRA, nil, &pixel)
                return pixel
            }
            if reads == 2 { return channel.next(from: pid, timeout: 6000) }
            if reads == 3 {
                XCTAssertEqual(launches, 1)
                XCTAssertTrue(capture.hasFrame)
                idle.fulfill()
            }
            return channel.next(from: pid)
        }
        capture.start()
        defer { capture.stop() }
        capture.selectStream("test")
        wait(for: [idle], timeout: 9)
    }

    func testLiveHelperWithoutFramesRestartsOnlyVideo() throws {
        let restarted = expectation(description: "replacement delivers a frame")
        let paused = expectation(description: "stale frame revoked")
        let received = expectation(description: "first frame")
        let capture = USBVideoCapture(coreVideo: true)
        var launches = 0
        capture.makeStream = { _, _ in
            launches += 1
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sleep")
            task.arguments = ["30"]
            return task
        }
        var previousPID: pid_t?
        capture.readFrame = { channel, pid in
            guard previousPID != pid else { return channel.next(from: pid) }
            previousPID = pid
            var pixel: CVPixelBuffer?
            CVPixelBufferCreate(nil, 16, 32, kCVPixelFormatType_32BGRA, nil, &pixel)
            return pixel
        }
        capture.onPause = { _ in
            XCTAssertFalse(capture.hasFrame)
            XCTAssertEqual(capture.panelSize, CGSize(width: 16, height: 32))
            paused.fulfill()
        }
        capture.onFrame = { _, id in
            XCTAssertEqual(id, "test")
            if launches == 1 {
                capture.expectFrameAfterInput()
                received.fulfill()
            } else {
                restarted.fulfill()
            }
        }
        capture.start()
        defer { capture.stop() }
        capture.selectStream("test")
        wait(for: [received, paused, restarted], timeout: 9, enforceOrder: true)
    }

    func testChannelsAreIndependent() throws {
        let a = try XCTUnwrap(CoreDeviceVideo())
        let b = try XCTUnwrap(CoreDeviceVideo())
        XCTAssertNotEqual(a.name, b.name)
        XCTAssertNil(a.next(from: getpid(), timeout: 1))
    }

    func testReleasesReceiveRight() throws {
        weak var released: CoreDeviceVideo?
        do {
            let channel = try XCTUnwrap(CoreDeviceVideo())
            released = channel
            XCTAssertNil(channel.next(from: getpid(), timeout: 1))
        }
        XCTAssertNil(released)
    }
}
