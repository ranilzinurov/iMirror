import XCTest
@testable import iMirror

final class HIDRecoveryTests: XCTestCase {
    func testNoHostRetriesAreBounded() {
        var policy = HIDRecovery()
        for expected in [HIDRecovery.Action.refresh, .refresh, .prompt, .prompt] {
            XCTAssertEqual(policy.next(activeHosts: 0, canIndicate: false, partial: false), expected)
        }
    }

    func testPreserveActiveHostsAndIncompleteSubscriptions() {
        var policy = HIDRecovery()
        for count in [1, 2] {
            XCTAssertEqual(policy.next(activeHosts: count, canIndicate: true, partial: true), .pause)
        }
        XCTAssertEqual(policy.next(activeHosts: 0, canIndicate: true, partial: true), .rediscover)
        XCTAssertEqual(policy.next(activeHosts: 0, canIndicate: false, partial: true), .pause)
    }
}
