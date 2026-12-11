import XCTest
@testable import MeumControl

final class UpdateOfferTests: XCTestCase {
    func testAReleaseWaitingForAwayIsNotMarkedOffered() {
        // a restart before the person is away finds it again
        XCTAssertEqual(UpdateOffer.step(found: "2.0", offered: nil, installWhenAway: true), .waitForAway)
        XCTAssertFalse(UpdateOffer.step(found: "2.0", offered: nil, installWhenAway: true).marksOffered)
        XCTAssertEqual(UpdateOffer.step(found: "2.0", offered: "1.9", installWhenAway: false), .offer)
        XCTAssertTrue(UpdateOffer.step(found: "2.0", offered: "1.9", installWhenAway: false).marksOffered)
        XCTAssertEqual(UpdateOffer.step(found: "2.0", offered: "2.0", installWhenAway: false), .nothing)
        XCTAssertEqual(UpdateOffer.step(found: "2.0", offered: "2.0", installWhenAway: true), .nothing)
    }

    func testOnlyAnHTTPSReleasePageIsKept() {
        XCTAssertEqual(UpdateOffer.page("https://example.com/r/2.0")?.absoluteString, "https://example.com/r/2.0")
        XCTAssertNil(UpdateOffer.page("http://example.com/r/2.0"))
        XCTAssertNil(UpdateOffer.page("file:///Applications/Calculator.app"))
        XCTAssertNil(UpdateOffer.page("x-other-app://open"))
        XCTAssertNil(UpdateOffer.page(nil))
    }
}
