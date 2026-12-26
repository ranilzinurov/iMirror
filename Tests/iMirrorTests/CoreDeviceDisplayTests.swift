import XCTest
@testable import iMirror

final class CoreDeviceDisplayTests: XCTestCase {
    func testSinglePanelWithoutIdentifier() {
        let panel = """
        {"backlightState":"activeOn","primary":true,"nativeSize":[828,1792],
         "currentOrientation":"rot0","nativeOrientation":"rot0","type":{"integrated":{}}}
        """
        func target(_ panels: String) -> String? {
            CoreDeviceControl.activeTouchDisplay(
                #"{"result":{"displays":[\#(panels),{"type":{"wireless":{}}}]}}"#,
                frameSize: CGSize(width: 828, height: 1792))?.uniqueID
        }
        XCTAssertEqual(target(panel), "nil")
        XCTAssertNil(target(panel + "," + panel))
        XCTAssertNil(target(panel.replacingOccurrences(of: "activeOn", with: "off")))
        XCTAssertNil(target(panel.replacingOccurrences(
            of: #""primary":true"#, with: #""primary":true,"active":false"#)))
    }

    func testUnfoldedDisplayUsesItsOwnTouchscreenAndNativeAxes() {
        let displays = """
        {"result":{"displays":[
          {"active":false,"primary":true,"uniqueId":"outer","nativeSize":[1398,2034],
           "nativeOrientation":"rot0","currentOrientation":"rot0","type":{"integrated":{}}},
          {"active":true,"primary":false,"uniqueId":"inner","nativeSize":[1878,2670],
           "nativeOrientation":"rot0","currentOrientation":"rot90","type":{"integrated":{}}},
          {"active":true,"uniqueId":"mirror","type":{"wireless":{}}}
        ]}}
        """
        let descriptors = """
        connectedDescriptor[0] serviceID:0x101 string:"CoreDevice touchscreen(outer)"
        connectedDescriptor[1] serviceID:0x102 string:"CoreDevice touchscreen(inner)"
        connectedDescriptor[2] serviceID:0x200 string:"CoreDevice keyboard"
        """
        let frameSize = CGSize(width: 2034, height: 1432)
        let target = CoreDeviceControl.activeTouchDisplay(displays, frameSize: frameSize)
        XCTAssertEqual(target?.uniqueID, "inner")
        XCTAssertEqual(target?.quarter, 1)
        XCTAssertEqual(CoreDeviceControl.touchscreenDescriptors(descriptors)["inner"], "0x102")
        XCTAssertNil(CoreDeviceControl.activeTouchDisplay(displays, frameSize: CGSize(width: 1398, height: 2034)))
        XCTAssertEqual(CoreDeviceControl.rotateTouch(["swipe", "0.25", "0.75", "0.5", "0.125", "0.3"], quarter: 1),
                       ["swipe", "0.75", "0.75", "0.125", "0.5", "0.3"])
    }
}

extension CoreDeviceDisplayTests {
    func testNativeCoreDeviceFrameUsesPanelAxesInLandscape() {
        let json = """
        {"result":{"displays":[{"primary":true,"backlightState":"activeOn","nativeSize":[828,1792],
        "currentOrientation":"rot90","nativeOrientation":"rot0","type":{"integrated":{}}}]}}
        """
        let raw = CGSize(width: 832, height: 1808)
        XCTAssertNil(CoreDeviceControl.activeTouchDisplay(json, frameSize: raw))
        XCTAssertEqual(CoreDeviceControl.activeTouchDisplay(json, frameSize: raw, nativeFrame: true)?.quarter, 1)
        XCTAssertEqual(MetalPreview.displaySize(raw, quarter: 1), CGSize(width: 1808, height: 832))
        XCTAssertEqual(MetalPreview.displaySize(raw, quarter: 2), raw)
    }
}
