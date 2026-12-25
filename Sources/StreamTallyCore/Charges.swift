import Foundation

/// A shipping charge Whatnot takes out of the balance after a sale: signature confirmation,
/// or a package that didn't match its label. Whatnot's own earnings for a show leave these
/// out, but its financial report lists each one with the show it belongs to.
public struct ShippingCharge: Equatable {
    public var shipment: String
    public var show: String
    public var amount: Decimal          // what it cost, so positive
}

public struct ShippingCharges: Equatable {
    /// Listed in Whatnot's financial report.
    public var charged: [ShippingCharge] = []
    /// Shipments that need a signature, not in the report yet (it runs about a day behind),
    /// at Whatnot's published price.
    public var expected: [ShippingCharge] = []
    /// Why the report couldn't be read, if it couldn't.
    public var problem: String?

    public init() {}
    public var total: Decimal { (charged + expected).reduce(0) { $0 + $1.amount } }
}

public enum Charges {
    static let missingPermission = "your token needs write access to reports"

    /// Whatnot's price for a required signature (help.whatnot.com, "Shipping protection and
    /// signature confirmation"). nil for a carrier it lists no price for.
    static func signaturePrice(_ carrier: String?) -> Decimal? {
        switch carrier?.lowercased() {
        case "usps": return dec("4.36")
        case "ups": return dec("6.25")
        default: return nil
        }
    }

    /// How long after a show a signature that isn't in the report is still expected to be.
    /// (Real ones were all charged within 6 days.)
    static let expectedFor: TimeInterval = 14 * 86400

    /// The shipping charges in a financial report, for every show in it.
    static func parse(_ csv: Data) throws -> [ShippingCharge] {
        let rows = table(csv)
        guard let head = rows.first,
              let type = head.firstIndex(of: "transaction_type"), let show = head.firstIndex(of: "livestream_id"),
              let shipment = head.firstIndex(of: "shipment_id"), let amount = head.firstIndex(of: "transaction_amount")
        else { throw WhatnotError(message: "Whatnot's financial report wasn't in the form StreamTally knows.") }
        return rows.dropFirst().compactMap { r in
            guard r.count == head.count, r[type] == "SHIPPING_CHARGE", !r[show].isEmpty,
                  let value = Decimal(string: r[amount], locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            return ShippingCharge(shipment: r[shipment], show: r[show], amount: -rounded(value))
        }
    }

    /// CSV text into rows of fields. Works on bytes: titles have commas, quotes and line breaks.
    static func table(_ data: Data) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = []
        var quoted = false
        let b = [UInt8](data)
        let (quote, comma, lf, cr) = (UInt8(ascii: "\""), UInt8(ascii: ","), UInt8(10), UInt8(13))
        func endField() { row.append(String(decoding: field, as: UTF8.self)); field = [] }
        var i = b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        while i < b.count {
            let c = b[i]
            if quoted {
                if c != quote { field.append(c) }
                else if i + 1 < b.count, b[i + 1] == quote { field.append(quote); i += 1 }
                else { quoted = false }
            } else if c == quote { quoted = true }
            else if c == comma { endField() }
            else if c == lf { endField(); rows.append(row); row = [] }
            else if c != cr { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endField(); rows.append(row) }
        return rows
    }
}

extension WhatnotAPI {
    struct ReportRun: Decodable {
        var id: String
        var status: String
        var report_url: String?
    }

    /// Has Whatnot make its financial report for these dates, and downloads it.
    func financialReport(from start: Date, to end: Date) async throws -> Data {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let body = try JSONSerialization.data(withJSONObject: ["report_parameters": [
            "report_type": "seller_financial_report", "start_date": f.string(from: start), "end_date": f.string(from: end)]])
        var run: ReportRun = try await get("/reports", body: body)
        var looks = 0
        while run.status == "pending" || run.status == "in_progress" {
            looks += 1
            if looks > 45 { throw WhatnotError(message: "Whatnot's financial report is taking too long.") }
            try await wait(1)
            run = try await get("/reports/\(run.id)")
        }
        guard run.status == "completed", let link = run.report_url.flatMap(URL.init(string:)), link.scheme == "https" else {
            throw WhatnotError(message: "Whatnot couldn't make its financial report.")
        }
        return try await download(link)
    }

    /// The shipments to look at for a show, if they're needed: for an estimate, or while a
    /// signature may not be in the report yet.
    public func recentShipments(_ show: Show, estimate: Bool, now: Date = Date()) async throws -> [Shipment]? {
        guard estimate || now.timeIntervalSince(show.start) < Charges.expectedFor else { return nil }
        return try await shipments(since: show.start.addingTimeInterval(-86400))
    }

    /// The shipping charges for a show. `shipments` are the account's shipments since the show
    /// (nil if the token can't read them).
    public func shippingCharges(show: Show, orders: [Order], shipments: [Shipment]?, now: Date = Date()) async throws -> ShippingCharges {
        var result = ShippingCharges()
        var all: [ShippingCharge] = []
        let start = show.start.addingTimeInterval(-86400)
        do {
            let end = min(now, show.start.addingTimeInterval(60 * 86400))
            if end > start { all = try Charges.parse(try await financialReport(from: start, to: end)) }
        } catch let e as WhatnotError {
            result.problem = e.status == 403 ? Charges.missingPermission : e.message
        }
        result.charged = all.filter { $0.show == show.id }

        guard let shipments, now.timeIntervalSince(show.start) < Charges.expectedFor else { return result }
        let ids = Set(orders.map(\.id))
        for s in shipments where s.signature_required == true && !s.isCancelled {
            guard let price = Charges.signaturePrice(s.tracking?.carrier),
                  !all.contains(where: { $0.shipment == s.id && $0.amount == price }) else { continue }
            let inside: Page<ShipmentItem> = try await get("/shipments/\(s.id)/items", ["limit": "50"])
            if inside.data.contains(where: { ids.contains($0.order_id ?? "") }) {
                result.expected.append(ShippingCharge(shipment: s.id, show: show.id, amount: price))
            }
        }
        return result
    }
}
