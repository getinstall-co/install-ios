import XCTest
@testable import InstallCore

final class EventsTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("install-test-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    func testRules() {
        XCTAssertNil(EventRules.problem(name: "purchase", revenue: 9.99, currency: "usd"))
        XCTAssertNotNil(EventRules.problem(name: "Purchase", revenue: nil, currency: nil))
        XCTAssertNotNil(EventRules.problem(name: String(repeating: "a", count: 41), revenue: nil, currency: nil))
        XCTAssertNotNil(EventRules.problem(name: "purchase", revenue: 10, currency: nil))
        XCTAssertNotNil(EventRules.problem(name: "purchase", revenue: 10, currency: "DOLLARS"))
        XCTAssertNotNil(EventRules.problem(name: "purchase", revenue: .infinity, currency: "USD"))
    }

    func testPayloadDropsValuesJsonCannotHold() {
        let event = EventPayload.make(name: "purchase", props: ["sku": "a1", "qty": 2, "bad": Date(), "nan": Double.nan], revenue: 5, currency: "eur")
        XCTAssertEqual(event["currency"] as? String, "EUR")
        let props = event["props"] as? [String: Any]
        XCTAssertEqual(props?.keys.sorted(), ["qty", "sku"])
        XCTAssertTrue((event["eventId"] as? String)?.hasPrefix("evt_") == true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(event))
    }

    func testStoreSurvivesRestartAndRemovesOnlySentIds() {
        let store = EventStore(file: file)
        store.append(["eventId": "evt_a", "name": "a"])
        store.append(["eventId": "evt_b", "name": "b"])
        let inFlight = Set(store.batch().compactMap { $0["eventId"] as? String })
        store.append(["eventId": "evt_c", "name": "c"])
        store.remove(ids: inFlight)

        let reopened = EventStore(file: file)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(reopened.batch().first?["eventId"] as? String, "evt_c")
    }

    func testBatchesAreCappedAndOldestDropWhenFull() {
        let store = EventStore(file: file, limit: 60)
        for index in 0..<75 { store.append(["eventId": "evt_\(index)", "name": "n"]) }
        XCTAssertEqual(store.count, 60)
        XCTAssertEqual(store.batch().count, EventRules.maxBatch)
        XCTAssertEqual(store.batch().first?["eventId"] as? String, "evt_15")
    }

    func testFlushOutcome() {
        XCTAssertEqual(FlushOutcome.from(status: 200), .remove)
        XCTAssertEqual(FlushOutcome.from(status: 400), .drop)
        XCTAssertEqual(FlushOutcome.from(status: 401), .keep)
        XCTAssertEqual(FlushOutcome.from(status: 429), .keep)
        XCTAssertEqual(FlushOutcome.from(status: 503), .keep)
        XCTAssertEqual(FlushOutcome.from(status: nil), .keep)
    }
}
