import XCTest
@testable import InstallCore

final class ReferrerTests: XCTestCase {
    func testRoundTrip() {
        let referrer = Referrer.playReferrer(clickId: "clk_1", params: ["promo": "SAVE10"], campaign: "summer")
        let parsed = Referrer.parse(referrer)
        XCTAssertEqual(parsed.clickId, "clk_1")
        XCTAssertEqual(parsed.params["promo"], "SAVE10")
        let invite = Referrer.playReferrer(clickId: "clk_1", params: ["install_ref": "anna"], path: "/invite", ts: 1_700_000_000_000)
        let restored = Referrer.parse(invite)
        XCTAssertEqual(restored.params["install_ref"], "anna")
        XCTAssertEqual(restored.params["install_path"], "/invite")
    }

    func testConversionValue() {
        XCTAssertEqual(ConversionValue.value(for: "purchase", schema: ["purchase": 1]), 1)
        XCTAssertNil(ConversionValue.value(for: "unknown", schema: [:]))
    }
}
