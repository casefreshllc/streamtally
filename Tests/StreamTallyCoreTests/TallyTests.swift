import XCTest
@testable import StreamTallyCore

final class TallyTests: XCTestCase {
    func load(_ index: Int) async throws -> (Show, [Order], [String: [OrderItem]], ShowAnalytics) {
        let api = Demo.api()
        let show = try await api.shows(status: "ended").data[index]
        let orders = try await OrderHistory(api: api).orders(show: show) { _ in }
        let items = try await ItemStore(file: nil).load(orders.map(\.id), api: api) { _ in }
        return (show, orders, items, try await api.analytics(show: show.id))
    }

    /// Real amounts: Whatnot said $15.02 earned on $18.00 sold.
    func testFeesMatchWhatnotToTheCent() async throws {
        let (_, orders, _, a) = try await load(1)
        XCTAssertEqual(orders.count, 3)
        XCTAssertEqual(Fees.learnCommission(orders, a), dec("0.075"))
        let estimate = Report(orders: orders, analytics: nil, commission: dec("0.075"))
        XCTAssertEqual(estimate.before, 18)
        XCTAssertEqual(estimate.after, dec("15.02"))
        XCTAssertTrue(estimate.isEstimate)
        let final = Report(orders: orders, analytics: a, commission: dec("0.08"))
        XCTAssertFalse(final.isEstimate)
        XCTAssertEqual(final.after, dec("15.02"))
        XCTAssertFalse(final.mismatch)
    }

    func testOnlyPaidSalesFromThisShowCount() async throws {
        let (_, orders, items, a) = try await load(0)
        var r = Report(orders: orders, analytics: a, commission: dec("0.075"))
        r.items = items
        XCTAssertEqual(orders.count, 10)
        XCTAssertEqual(r.sold.count, 7)
        XCTAssertEqual(r.failed.count, 1)
        XCTAssertEqual(r.giveaways.count, 2)
        XCTAssertEqual(r.before, 547)
        XCTAssertTrue(r.isEstimate)
        XCTAssertNil(Fees.learnCommission(orders, a))
    }

    func testItemsAreGrouped() async throws {
        let (show, orders, items, a) = try await load(0)
        let r = Report(orders: orders, analytics: a, commission: dec("0.08"))
        let lines = Tally.lines(r.sold, items: items, options: ListOptions())
        XCTAssertEqual(lines.map(\.quantity), [6, 3, 1, 1])
        XCTAssertEqual(lines[0].sales, 330)
        XCTAssertEqual(lines[1].title, "1x Space Saga Booster - Rip Only")
        XCTAssertEqual(lines[1].average, dec("34.67"))
        XCTAssertEqual(lines.reduce(0) { $0 + $1.sales }, r.before)

        let packs = Tally.lines(r.sold, items: items, options: ListOptions(countPacks: true))
        XCTAssertEqual(packs.first { $0.title.hasPrefix("Space") }?.quantity, 6)
        XCTAssertEqual(packs.first { $0.title.hasPrefix("Space") }?.sales, 200)

        let apart = Tally.lines(r.sold, items: items, options: ListOptions(groupNumbered: false))
        XCTAssertEqual(apart.count, 6)

        let free = Tally.lines(r.giveaways, items: items, options: ListOptions())
        XCTAssertEqual(free.map(\.quantity), [2])
        let csv = Tally.csv(show, r, sold: lines, giveaways: free)
        XCTAssertTrue(csv.contains("\"1X Dragon Collector Pack - Rip Only\",Sold,6,55.00,330.00"))
        XCTAssertTrue(csv.contains("\"Sales before fees\",,,,547.00"))
    }

    func testNames() {
        XCTAssertEqual(Tally.name("#7", ListOptions()).title, "#7")
        XCTAssertEqual(Tally.name("  Two   spaces ", ListOptions()).title, "Two spaces")
        XCTAssertEqual(Tally.name("", ListOptions()).title, "Untitled item")
        XCTAssertEqual(Tally.name("10X Pack #3", ListOptions(countPacks: true)).packs, 10)
        XCTAssertEqual(Tally.name("2x4 lumber", ListOptions(countPacks: true)).packs, 1)
    }

    func testCreditDoesNotLowerTheOrder() throws {
        let json = #"{"id":"1","status":"pending_fulfillment","show_id":null,"transaction_type":"auction","amounts":{"subtotal":{"amount":"37","currency":"USD"},"shipping":{"amount":"4.47","currency":"USD"},"tax":{"amount":"3.32","currency":"USD"},"applied_discount":null,"total":{"amount":"29.79","currency":"USD"}},"created_at":"2026-12-22T02:38:03.090Z","cancelled_at":null}"#
        let o = try WhatnotAPI.decoder.decode(Order.self, from: Data(json.utf8))
        XCTAssertEqual(o.gross, dec("44.79"))
        XCTAssertEqual(o.state, .paid)
    }

    func testRateLimit() async throws {
        XCTAssertEqual(WhatnotAPI.perSecond("2, 2;w=1"), 2)
        XCTAssertEqual(WhatnotAPI.perSecond("10, 10;w=1"), 10)
        XCTAssertNil(WhatnotAPI.perSecond(""))
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count()
        let api = WhatnotAPI(token: "x", perSecond: 0, retryDelay: 0.01) { req in
            count.n += 1
            if count.n < 3 {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil,
                                                headerFields: ["Retry-After": "1"])!)
            }
            return try await Demo.transport(req)
        }
        let me = try await api.me()
        XCTAssertEqual(me.username, "demo_seller")
        XCTAssertEqual(count.n, 3)
    }

    func testBadTokenIsExplained() async {
        let api = WhatnotAPI(token: "x", perSecond: 0) { req in
            (Data(), HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await api.check()
            XCTFail("should have thrown")
        } catch { XCTAssertEqual((error as? WhatnotError)?.status, 401) }
    }
}
