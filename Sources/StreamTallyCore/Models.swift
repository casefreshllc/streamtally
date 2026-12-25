import Foundation

// The parts of Whatnot's Seller API (REST v2) answers that StreamTally uses.

public struct Money: Codable, Equatable {
    public var amount: Decimal
    public var currency: String

    enum CodingKeys: String, CodingKey { case amount, currency }

    public init(_ amount: Decimal, _ currency: String = "USD") {
        self.amount = amount
        self.currency = currency
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let text = try c.decode(String.self, forKey: .amount)      // Whatnot sends amounts as text
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(forKey: .amount, in: c, debugDescription: "Not an amount: \(text)")
        }
        amount = value
        currency = try c.decode(String.self, forKey: .currency)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("\(amount)", forKey: .amount)
        try c.encode(currency, forKey: .currency)
    }
}

public struct Page<T: Decodable>: Decodable {
    public var data: [T]
    public var next_cursor: String?
}

public struct User: Decodable {
    public var username: String?
    public var display_name: String?
}

public struct Show: Decodable, Identifiable, Hashable {
    public var id: String
    public var title: String?
    public var status: String
    public var scheduled_start_at: Date?
    public var ended_at: Date?
    public var created_at: Date?

    public var start: Date { scheduled_start_at ?? created_at ?? .distantPast }
    public var isLive: Bool { status == "live" }
    public var name: String {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled show" : t
    }
}

public struct Order: Decodable, Identifiable {
    public struct Amounts: Decodable {
        public var subtotal: Money
        public var shipping: Money?
        public var tax: Money?
    }

    public enum State { case paid, waiting, failed }

    public var id: String
    public var status: String
    public var show_id: String?
    public var transaction_type: String?
    public var amounts: Amounts
    public var created_at: Date
    public var cancelled_at: Date?

    public var isGiveaway: Bool { transaction_type == "giveaway" }

    /// An order is "pending" until the payment goes through, then "pending_fulfillment" and
    /// later "completed". "failed" (payment declined) and "cancelled" orders aren't sales.
    public var state: State {
        let s = status.lowercased()
        if cancelled_at != nil || s.contains("fail") || s.contains("cancel") || s.contains("refund") { return .failed }
        return s == "pending" ? .waiting : .paid
    }

    /// What payment processing is charged on: item price + shipping + tax. (The API's own
    /// "total" can be lower, when the buyer pays part of it with Whatnot credit.)
    public var gross: Decimal {
        amounts.subtotal.amount + (amounts.shipping?.amount ?? 0) + (amounts.tax?.amount ?? 0)
    }
}

public struct OrderItem: Codable {
    public struct Purchased: Codable { public var title: String? }
    public var id: String
    public var purchased_item: Purchased?
    public var quantity: Int
    public var unit_price: Money
    public var shipment_id: String?         // missing from items saved by 1.2.0 and older
}

public struct Shipment: Decodable {
    public var id: String
    public var status: String?
    public var created_at: Date
    /// What the seller pays to ship it: giveaways, mostly. 0 when the buyer paid.
    public var seller_paid_shipping_cost: Money?
    public var signature_required: Bool?
    public var tracking: Tracking?

    public struct Tracking: Decodable { public var carrier: String? }
    public var isCancelled: Bool { (status ?? "").lowercased().contains("cancel") }
}

struct ShipmentItem: Decodable { var order_id: String? }

public struct ShowAnalytics: Decodable {
    /// GENERATED, PENDING (still being worked out), NOT_ENDED or WILL_NOT_BE_CALCULATED.
    public var calculation_status: String
    public var sales: Money?
    public var estimated_earnings: Money?
    public var giveaway_spend: Money?

    /// Whatnot's own before- and after-fee totals, once they're ready.
    public var totals: (sales: Decimal, earnings: Decimal)? {
        guard calculation_status == "GENERATED", let s = sales, let e = estimated_earnings else { return nil }
        return (s.amount, e.amount)
    }
}
