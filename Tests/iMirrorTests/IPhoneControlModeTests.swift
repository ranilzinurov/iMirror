import XCTest
@testable import iMirror

final class IPhoneControlModeTests: XCTestCase {
    func testDefaultAndExplicitFallback() {
        XCTAssertEqual(IPhoneControlMode(preference: nil), .bluetooth)
        XCTAssertEqual(IPhoneControlMode(preference: "unknown"), .bluetooth)
        XCTAssertFalse(IPhoneControlMode.bluetooth.usesAutomation)
        XCTAssertTrue(IPhoneControlMode(preference: "wda").usesAutomation)
        XCTAssertEqual(IPhoneControlMode(preference: "wired"), .wired)
    }

    func testBluetoothRequiresOnlyLiveUSBAndMouse() {
        let mode = IPhoneControlMode.bluetooth
        XCTAssertTrue(mode.ready(usb: true, mouse: true, wired: false, automation: false))
        XCTAssertFalse(mode.ready(usb: false, mouse: true, wired: true, automation: true))
        XCTAssertFalse(mode.ready(usb: true, mouse: false, wired: true, automation: true))
        XCTAssertFalse(IPhoneControlMode.wda.ready(usb: true, mouse: true, wired: true, automation: false))
    }

    func testBluetoothUsesCurrentFrameAndNeverStaleAutomationSize() {
        let frame = CGSize(width: 1792, height: 828)
        let old = CGSize(width: 414, height: 896)
        XCTAssertEqual(IPhoneControlMode.bluetooth.inputSize(usb: frame, automation: old), frame)
        XCTAssertNil(IPhoneControlMode.bluetooth.inputSize(usb: nil, automation: old))
        XCTAssertEqual(IPhoneControlMode.wda.inputSize(usb: frame, automation: old), old)
    }
}
