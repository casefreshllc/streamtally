import XCTest
@testable import StreamTallyCore

final class TallyTests: XCTestCase {
    let later = Demo.t0.addingTimeInterval(30 * 86400)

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
        let estimate = Report(orders: orders, analytics: nil, commission: Commission(dec("0.075")))
        XCTAssertEqual(estimate.before, 18)
        XCTAssertEqual(estimate.after, dec("15.02"))
        XCTAssertTrue(estimate.isEstimate)
        let final = Report(orders: orders, analytics: a, commission: Commission(dec("0.08")))
        XCTAssertFalse(final.isEstimate)
        XCTAssertEqual(final.after, dec("15.02"))
        XCTAssertFalse(final.mismatch)
    }

    func testOnlyPaidSalesFromThisShowCount() async throws {
        let (_, orders, items, a) = try await load(0)
        var r = Report(orders: orders, analytics: a, commission: Commission(dec("0.075")))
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
        let r = Report(orders: orders, analytics: a, commission: Commission(dec("0.08")))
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

    /// Giveaway shipping comes off an estimate, only for this show's shipments. Checked against
    /// a real show: 15 giveaway letters at $0.78 were the whole $11.70 the estimate was off by.
    func testGiveawayShippingComesOffTheEstimate() async throws {
        let api = Demo.api()
        let shows = try await api.shows(status: "ended").data
        let r = try await Export.report(for: shows[0], api: api, items: ItemStore(file: nil), commission: Commission(dec("0.075")), now: later)
        XCTAssertEqual(r.shipping, dec("1.56"))
        XCTAssertEqual(r.earnings, dec("484.41"))
        XCTAssertEqual(r.fees, r.before - r.after)
        // Whatnot's own earnings already have it taken off.
        let done = try await Export.report(for: shows[1], api: api, items: ItemStore(file: nil), commission: Commission(dec("0.08")), now: later)
        XCTAssertNil(done.shippingCosts)
        XCTAssertEqual(done.after, dec("15.02"))
    }

    func testTokenWithoutShipmentsStillWorks() async throws {
        let api = WhatnotAPI(token: "x", perSecond: 0) { req in
            if req.url!.path.hasSuffix("/shipments") {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            return try await Demo.transport(req)
        }
        let show = try await api.shows(status: "ended").data[0]
        let r = try await Export.report(for: show, api: api, items: ItemStore(file: nil), commission: Commission(dec("0.075")), now: later)
        XCTAssertNil(r.shippingCosts)
        XCTAssertEqual(r.earnings, dec("485.97"))
        XCTAssertEqual(r.charges.charged.count, 1)          // the report still works
    }

    /// Checked against a real show: earnings of $5,490.57, a $4.36 signature, $5,486.21 paid.
    func testShippingChargesComeOff() async throws {
        let api = Demo.api()
        let shows = try await api.shows(status: "ended").data
        let r = try await Export.report(for: shows[0], api: api, items: ItemStore(file: nil), commission: Commission(dec("0.075")), now: later)
        XCTAssertEqual(r.charges.charged.map(\.shipment), ["7100"])     // not the other show's
        XCTAssertEqual(r.charges.expected, [])                         // too long ago to still be coming
        XCTAssertEqual(r.after, dec("480.05"))
        XCTAssertTrue(Tally.csv(shows[0], r, sold: [], giveaways: []).contains("\"Shipping charges (included in fees)\",,,,4.36"))

        // The day after, a signature that isn't in the report yet is expected.
        let soon = try await Export.report(for: shows[0], api: api, items: ItemStore(file: nil), commission: Commission(dec("0.075")),
                                           now: Demo.t0.addingTimeInterval(86400))
        XCTAssertEqual(soon.charges.expected.map(\.shipment), ["7106"])
        XCTAssertEqual(soon.after, dec("475.69"))
        XCTAssertNil(soon.charges.problem)
    }

    func testTokenThatCannotMakeReports() async throws {
        let api = WhatnotAPI(token: "x", perSecond: 0) { req in
            if req.httpMethod == "POST" {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            return try await Demo.transport(req)
        }
        let show = try await api.shows(status: "ended").data[1]
        let r = try await Export.report(for: show, api: api, items: ItemStore(file: nil), commission: Commission(dec("0.075")), now: later)
        XCTAssertEqual(r.after, dec("15.02"))
        XCTAssertEqual(r.charges.problem, Charges.missingPermission)
    }

    func testReportTable() throws {
        let rows = Charges.table(Data("a,b\r\n\"x, \"\"y\"\"\nz\",\r\n1,2".utf8))
        XCTAssertEqual(rows, [["a", "b"], ["x, \"y\"\nz", ""], ["1", "2"]])
        XCTAssertThrowsError(try Charges.parse(Data("something,else\n1,2\n".utf8)))
    }

    /// Items saved by an older version don't have their shipment, so they're asked for again.
    func testOlderSavedItemsGetTheirShipment() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"108":[{"id":"9108","purchased_item":{"title":"Giveaway #1"},"quantity":1,"unit_price":{"amount":"0","currency":"USD"}}]}"#.utf8).write(to: file)
        let store = ItemStore(file: file)
        let before = try await store.load(["108"], api: Demo.api()) { _ in }
        XCTAssertNil(before["108"]?.first?.shipment_id)
        let after = try await store.load(["108"], api: Demo.api(), withShipments: true) { _ in }
        XCTAssertEqual(after["108"]?.first?.shipment_id, "7108")
    }

    /// The same real show, had it been on a half-off day: 7.5% becomes 3.75%, processing stays.
    func testPromotionIsTakenOffEachOrder() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let (_, orders, _, _) = try await load(1)
        let day = Export.stamp(orders[0].created_at, "yyyy-MM-dd", utc)
        let half = [Promotion(name: "Half off", from: day, through: day, off: 50)]
        let promo = Commission(dec("0.075"), promotions: half, timeZone: utc)
        XCTAssertEqual(Report(orders: orders, analytics: nil, commission: promo).after, dec("15.70"))

        // A finished half-off show still gives the normal rate for the next ones.
        let done = ShowAnalytics(calculation_status: "GENERATED", sales: Money(18), estimated_earnings: Money(dec("15.70")),
                                 giveaway_spend: Money(0))
        XCTAssertEqual(Fees.learnCommission(orders, done, promotions: promo), dec("0.075"))

        // Set by hand for the show: used as it is.
        var own = promo
        own.shows = ["this": dec("0.05")]
        XCTAssertEqual(own.on("this").rate(at: orders[0].created_at), dec("0.05"))
        XCTAssertEqual(own.on("other").rate(at: orders[0].created_at), dec("0.0375"))
    }

    /// $46 at 7.5% is $3.45, and half off that is $1.73 (rounded), leaving $1.72. 3.75% of $46 would be $1.73.
    func testDiscountIsRoundedLikeWhatnot() {
        let day = ISO8601DateFormatter().date(from: "2026-12-25T15:00:00-05:00")!, before = day.addingTimeInterval(-7 * 86400)
        let c = Commission(dec("0.075"), promotions: Promotions.builtIn, timeZone: TimeZone(identifier: "America/New_York")!)
        XCTAssertEqual(c.charge(46, at: day), dec("1.72"))
        XCTAssertEqual(c.charge(25, at: day), dec("0.94"))
        XCTAssertEqual(c.charge(33, at: day), dec("1.24"))
        XCTAssertEqual(c.charge(46, at: before), dec("3.45"))
    }

    func testPromotionDaysAreTheSellers() {
        let c = Commission(dec("0.08"), promotions: Promotions.builtIn, timeZone: TimeZone(identifier: "America/New_York")!)
        func at(_ s: String) -> Decimal { c.rate(at: ISO8601DateFormatter().date(from: s)!) }
        XCTAssertEqual(at("2026-12-23T23:59:59-05:00"), dec("0.08"))
        XCTAssertEqual(at("2026-12-24T00:00:00-05:00"), dec("0.04"))
        XCTAssertEqual(at("2026-12-26T23:59:59-05:00"), dec("0.04"))
        XCTAssertEqual(at("2026-12-27T00:00:00-05:00"), dec("0.08"))
    }

    func testPromotionsFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("promotions.json")
        let list = try XCTUnwrap(Promotions.read(Data(contentsOf: file)))
        for p in Promotions.builtIn {
            XCTAssertTrue(list.contains { $0.from == p.from && $0.through == p.through && $0.off == p.off })
        }
        XCTAssertNil(Promotions.read(Data("404: Not Found".utf8)))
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
