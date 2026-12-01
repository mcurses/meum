import XCTest
@testable import MeumControl

final class SettingsLinkTests: XCTestCase {
    func pane(_ s: String) -> String? { SettingsLink.pane(of: URL(string: s)!) }

    func testKnownPanes() {
        XCTAssertEqual(pane("meum://settings?pane=widgets"), "widgets")
        XCTAssertEqual(pane("meum://settings?pane=shortcuts"), "shortcuts")
        XCTAssertEqual(pane("meum://settings"), "")
        XCTAssertEqual(pane("meum://settings/"), "")
    }

    func testRefused() {
        XCTAssertNil(pane("meum://settings?pane=nope"))
        XCTAssertNil(pane("meum://settings?pane="))
        XCTAssertNil(pane("meum://settings/x?pane=widgets"))
        XCTAssertNil(pane("meum://open?pane=widgets"))
        XCTAssertNil(pane("other://settings?pane=widgets"))
    }
}
