import XCTest
@testable import iMirror

final class WiredReportsTests: XCTestCase {
    func testMotionBackpressurePreservesContactBoundaries() {
        var q = WiredReports()
        q.append("D0 0")
        for x in 1...1000 { q.append("M\(x) 0") }
        for record in ["U1000 0","D2 2","M3 3","U3 3"] { q.append(record) }
        XCTAssertEqual(q.take(), "D0 0")
        XCTAssertEqual(q.pending, ["M1000 0","U1000 0","D2 2","M3 3","U3 3"])
    }
    func testMapping() {
        let p = WheelTicks.position(CGPoint(x: 0, y: 1), size: CGSize(width: 1, height: 1))
        XCTAssertEqual((0...3).compactMap { WiredReports.position(p, quarter: $0) },
                       ["0 32767","32767 32767","32767 0","0 0"])
        XCTAssertNil(WiredReports.position([], quarter: 0))
    }
}

extension WiredReportsTests {
    @MainActor
    func testSwitcherReleasesTouchAndKeepsHomePairTogether() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = dir.appendingPathComponent("bridge")
        let log = dir.appendingPathComponent("reports")
        try """
        #!/bin/sh
        while read -r line; do
          echo "$line" >> "$2/reports"
          printf +
        done
        """.write(to: bridge, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bridge.path)
        let pointer = WiredPointer()
        defer { pointer.stop() }
        let ready = expectation(description: "channel open")
        pointer.ready = { ready.fulfill() }
        pointer.configure(path: bridge.path, id: dir.path, service: "test", quarter: 0)
        wait(for: [ready], timeout: 3)
        XCTAssertTrue(pointer.begin([1,1,0,2,0]))
        pointer.appSwitcher()
        XCTAssertTrue(pointer.begin([1,3,0,4,0]))
        pointer.finish()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if (try String(contentsOf: log, encoding: .utf8)).hasSuffix("U3 4\n") { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "P\nD1 2\nU1 2\nH\nH\nD3 4\nU3 4\n")
    }
}
