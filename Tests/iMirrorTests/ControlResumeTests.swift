import XCTest
@testable import iMirror

final class ControlResumeTests: XCTestCase {
    func testColdStartRequiresBothPreviouslyEnabledDevices() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let phone = UUID()
        let saved = ControlResume(defaults: defaults)
        XCTAssertFalse(saved.matches("usb", phone))
        saved.remember("usb", phone, enabled: true)
        let next = ControlResume(defaults: defaults)
        XCTAssertTrue(next.matches("usb", phone))
        XCTAssertFalse(next.matches("other", phone))
        XCTAssertFalse(next.matches("usb", UUID()))
        XCTAssertFalse(next.matches("", phone))
        XCTAssertFalse(next.matches("usb", nil))
        next.remember("usb", phone, enabled: false)
        XCTAssertFalse(saved.matches("usb", phone))
    }
}
