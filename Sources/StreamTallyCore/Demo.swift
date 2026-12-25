import Foundation

/// A made-up account that answers like Whatnot does. Used by the tests and for the build's
/// screenshots (STREAMTALLY_DEMO=1); it never contacts Whatnot.
public enum Demo {
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    static let newShow = "00000000-0000-4000-8000-000000000001"
    static let smallShow = "00000000-0000-4000-8000-000000000002"
    static let t0 = Date(timeIntervalSince1970: 1_797_900_000)

    static func money(_ s: String) -> [String: Any] { ["amount": s, "currency": "USD"] }

    static func order(_ id: Int, show: String, type: String = "auction", status: String = "pending_fulfillment",
                      _ sub: String, _ ship: String, _ tax: String, at: Date) -> [String: Any] {
        ["id": "\(id)", "status": status, "show_id": show, "transaction_type": type,
         "amounts": ["subtotal": money(sub), "shipping": money(ship), "tax": money(tax),
                     "applied_discount": NSNull(), "total": money(sub)],
         "created_at": iso(at), "updated_at": iso(at), "cancelled_at": NSNull()]
    }

    // (type, status, title, quantity, unit price, shipping, tax)
    static let sales: [(String, String, String, Int, Int, String, String)] = [
        ("buy_it_now", "pending_fulfillment", "1X Dragon Collector Pack - Rip Only", 4, 55, "7.75", "18.43"),
        ("buy_it_now", "pending_fulfillment", "1X Dragon Collector Pack - Rip Only ", 2, 55, "4.85", "11.28"),
        ("auction", "pending_fulfillment", "1x Space Saga Booster - Rip Only #1", 1, 33, "4.47", "2.38"),
        ("auction", "pending_fulfillment", "1x Space Saga Booster - Rip Only #2", 1, 36, "0.38", "2.60"),
        ("auction", "pending_fulfillment", "1x Space Saga Booster - Rip Only #3", 1, 35, "0.40", "2.55"),
        ("auction", "failed", "1x Space Saga Booster - Rip Only #4", 1, 34, "0.40", "2.50"),
        ("auction", "pending_fulfillment", "3x Space Saga Booster - Rip Only #1", 1, 96, "0.40", "7.02"),
        ("auction", "pending_fulfillment", "Foil Clockwork Snake #40", 1, 17, "5.25", "1.73"),
        ("giveaway", "pending_fulfillment", "Giveaway #1", 1, 0, "0", "0"),
        ("giveaway", "pending_fulfillment", "Giveaway #2", 1, 0, "0", "0"),
    ]

    static func answer(_ path: String, _ query: [String: String]) -> (Int, Any) {
        let shows: [[String: Any]] = [
            ["id": newShow, "title": "🔥 Pack Rips & Giveaways 🔥", "status": "ended",
             "scheduled_start_at": iso(t0), "ended_at": iso(t0.addingTimeInterval(7200)), "created_at": iso(t0)],
            ["id": smallShow, "title": "Quick Afternoon Show", "status": "ended",
             "scheduled_start_at": iso(t0.addingTimeInterval(-86400 * 2)),
             "ended_at": iso(t0.addingTimeInterval(-86400 * 2 + 1800)), "created_at": iso(t0.addingTimeInterval(-86400 * 3))],
        ]
        var orders = sales.enumerated().map { i, s in
            order(100 + i, show: newShow, type: s.0, status: s.1, "\(s.3 * s.4)", s.5, s.6,
                  at: t0.addingTimeInterval(Double(i + 1) * 300))
        }
        // The amounts of a real show whose earnings are known: $18.00 sold, $15.02 earned.
        let small = t0.addingTimeInterval(-86400 * 2 + 600)
        orders += [order(1, show: smallShow, "1", "4.47", "0.1", at: small),
                   order(2, show: smallShow, "1", "0.38", "0.1", at: small.addingTimeInterval(60)),
                   order(3, show: smallShow, "16", "0.4", "1.64", at: small.addingTimeInterval(120))]
        orders.sort { ($0["created_at"] as! String) > ($1["created_at"] as! String) }

        if path == "/users/me" { return (200, ["username": "demo_seller"]) }
        if path == "/shows" {
            return (200, ["data": query["status"] == "ended" ? shows : [], "next_cursor": NSNull()] as [String: Any])
        }
        if path == "/orders" {                      // in pages of 5, to test paging
            let from = Int(query["cursor"] ?? "0") ?? 0
            let to = min(from + 5, orders.count)
            return (200, ["data": Array(orders[from..<to]), "next_cursor": to < orders.count ? "\(to)" as Any : NSNull()] as [String: Any])
        }
        if path == "/analytics/shows/\(smallShow)" {
            return (200, ["calculation_status": "GENERATED", "sales": money("18.00"),
                          "estimated_earnings": money("15.02"), "giveaway_spend": money("0.00")] as [String: Any])
        }
        if path == "/analytics/shows/\(newShow)" {
            return (200, ["calculation_status": "PENDING", "sales": NSNull(), "estimated_earnings": NSNull(),
                          "giveaway_spend": NSNull()] as [String: Any])
        }
        if path == "/shipments" {                   // the two giveaways cost $0.78 each; 7999 is another show's
            let made: [(String, String)] = [("7999", "5"), ("7109", "0.78"), ("7108", "0.78"), ("7106", "0"), ("7100", "0")]
            return (200, ["data": made.map { ["id": $0.0, "status": "created", "created_at": iso(t0.addingTimeInterval(3000)),
                                              "seller_paid_shipping_cost": money($0.1), "signature_required": ["7100", "7106", "7999"].contains($0.0),
                                              "tracking": ["carrier": "usps"]] as [String: Any] },
                          "next_cursor": NSNull()] as [String: Any])
        }
        if path == "/reports" { return (201, ["id": "r1", "status": "pending", "report_url": NSNull()] as [String: Any]) }
        if path == "/reports/r1" { return (200, ["id": "r1", "status": "completed", "report_url": "https://demo.invalid/report.csv"]) }
        let bits = path.split(separator: "/")
        if bits.count == 3, bits[0] == "shipments" {        // shipment 7100 holds order 100, and so on
            return (200, ["data": [["id": "1", "order_id": String(bits[1].dropFirst())]], "next_cursor": NSNull()] as [String: Any])
        }
        if bits.count == 3, bits[0] == "orders", let id = Int(bits[1]) {
            let s = id >= 100 ? sales[id - 100] : ("", "", "Single Booster", 1, id == 3 ? 16 : 1, "", "")
            return (200, ["data": [["id": "9\(id)", "order_id": "\(id)", "purchased_item": ["title": s.2, "sku": NSNull()],
                                    "quantity": s.3, "shipment_id": "7\(id)", "unit_price": money("\(s.4)")] as [String: Any]],
                          "next_cursor": NSNull()] as [String: Any])
        }
        return (404, [String: Any]())
    }

    /// The new show has one signature charge listed (7100); 7106's isn't in the report yet.
    static let financialReport = """
    transaction_completed_at_utc,transaction_type,transaction_message,listing_title,livestream_id,shipment_id,transaction_amount\r
    2026-12-22 01:00:00,ORDER_EARNINGS,Sold,"Pack, ""Foil"" 🔥
    second line",\(newShow),7100,190.55\r
    2026-12-22 02:00:00,SHIPPING_CHARGE,Whatnot platform charge for shipping adjustment on Shipment #7100.,,\(newShow),7100,-4.36\r
    2026-12-22 02:00:00,SHIPPING_CHARGE,Whatnot platform charge for shipping adjustment on Shipment #7999.,,another-show,7999,-4.36\r

    """

    public static func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url!.host == "demo.invalid" {
            let ok = request.value(forHTTPHeaderField: "Authorization") == nil     // the token must not be sent there
            return (Data(financialReport.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 400, httpVersion: nil, headerFields: nil)!)
        }
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let path = parts.path.replacingOccurrences(of: "/seller-api/rest/v2", with: "")
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let (status, body) = answer(path, query)
        return (try JSONSerialization.data(withJSONObject: body),
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    public static func api() -> WhatnotAPI { WhatnotAPI(token: "demo", perSecond: 0, retryDelay: 0.01, transport: transport) }
}
