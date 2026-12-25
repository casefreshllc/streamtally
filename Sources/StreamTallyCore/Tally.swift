import Foundation

public func rounded(_ value: Decimal, _ places: Int = 2) -> Decimal {
    var v = value, out = Decimal()
    NSDecimalRound(&out, &v, places, .plain)
    return out
}

func dec(_ s: String) -> Decimal { Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))! }

/// Whatnot's fees, for shows Whatnot hasn't worked out the earnings of yet.
/// Checked against a real show: three orders, $18.00 sold, 7.5% commission -> $15.02.
public enum Fees {
    static let processingRate = dec("0.029")
    static let processingFlat = dec("0.30")
    /// Whatnot's standard US commission, used until StreamTally has learned the account's own.
    public static let standardCommission = dec("0.08")

    /// 2.9% of everything the buyer pays (with shipping and tax) + 30¢, per order.
    static func processing(_ o: Order) -> Decimal { rounded(o.gross * processingRate + processingFlat) }

    public static func estimate(_ sales: [Order], commission: Commission) -> Decimal {
        sales.reduce(0) { sum, o in
            let price = o.amounts.subtotal.amount
            return price > 0 ? sum + rounded(price * commission.rate(at: o.created_at)) + processing(o) : sum
        }
    }

    /// The commission rate Whatnot really charged on a finished show (it goes down as sales go
    /// up, so it isn't the same for everyone or every month), to the nearest 0.25%. This is the
    /// normal rate: what `promotions` took off is put back.
    public static func learnCommission(_ orders: [Order], _ a: ShowAnalytics, promotions: Commission = Commission(0)) -> Decimal? {
        guard let t = a.totals, t.sales > 0 else { return nil }
        let sales = orders.filter { $0.state == .paid && $0.amounts.subtotal.amount > 0 }
        guard sales.reduce(Decimal(0), { $0 + $1.amounts.subtotal.amount }) == t.sales else { return nil }
        let giveaways = abs(a.giveaway_spend?.amount ?? 0)
        let left = t.sales - t.earnings - giveaways - sales.reduce(Decimal(0)) { $0 + processing($1) }
        let charged = sales.reduce(Decimal(0)) { $0 + $1.amounts.subtotal.amount * promotions.share(at: $1.created_at) }
        guard charged > 0 else { return nil }
        let rate = rounded(left / charged * 400, 0) / 400
        return rate >= dec("0.02") && rate <= dec("0.12") ? rate : nil
    }
}

/// One line of the item list.
public struct ItemLine: Identifiable, Equatable {
    public var id: String
    public var title: String
    public var quantity: Int
    public var sales: Decimal
    public var average: Decimal { quantity > 0 ? rounded(sales / Decimal(quantity)) : 0 }
}

public struct ListOptions: Equatable {
    /// "Booster #12" and "Booster #13" are one line, "Booster".
    public var groupNumbered = true
    /// "3x Booster" counts as 3 of "Booster".
    public var countPacks = false
    public init(groupNumbered: Bool = true, countPacks: Bool = false) {
        self.groupNumbered = groupNumbered
        self.countPacks = countPacks
    }
}

public enum Tally {
    /// The item's name for the list, and how many one of it stands for.
    public static func name(_ raw: String, _ o: ListOptions) -> (title: String, packs: Int) {
        var t = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if o.groupNumbered, let r = t.range(of: #"\s*#\s*\d+$"#, options: .regularExpression), r.lowerBound > t.startIndex {
            t.removeSubrange(r)
        }
        var packs = 1
        if o.countPacks, let r = t.range(of: #"^\d{1,3}\s*[xX]\s+"#, options: .regularExpression),
           let n = Int(t[r].prefix { $0.isNumber }), n > 0, r.upperBound < t.endIndex {
            packs = n
            t.removeSubrange(r)
        }
        return (t.isEmpty ? "Untitled item" : t, packs)
    }

    public static func lines(_ orders: [Order], items: [String: [OrderItem]], options: ListOptions) -> [ItemLine] {
        var byKey: [String: ItemLine] = [:]
        for order in orders {
            guard let list = items[order.id] else { continue }
            var amounts = list.map { $0.unit_price.amount * Decimal($0.quantity) }
            // What was really charged for the order wins, so the list always adds up to the total.
            if let last = amounts.indices.last {
                amounts[last] += order.amounts.subtotal.amount - amounts.reduce(0, +)
            }
            for (item, amount) in zip(list, amounts) {
                let (title, packs) = name(item.purchased_item?.title ?? "", options)
                let key = title.lowercased()
                var line = byKey[key] ?? ItemLine(id: key, title: title, quantity: 0, sales: 0)
                line.quantity += item.quantity * packs
                line.sales += amount
                byKey[key] = line
            }
        }
        return byKey.values.sorted { ($0.sales, $0.quantity, $1.title) > ($1.sales, $1.quantity, $0.title) }
    }

    /// Text for a spreadsheet (.csv). Titles that could be taken for a formula are kept as text.
    public static func csv(_ show: Show, _ r: Report, sold: [ItemLine], giveaways: [ItemLine]) -> String {
        func q(_ s: String) -> String {
            let safe = s.first.map { "=+-@\t".contains($0) } == true ? "'" + s : s
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        func m(_ d: Decimal) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), NSDecimalNumber(decimal: d).doubleValue) }
        var rows = ["Item,Type,Quantity,Average price,Sales"]
        rows += sold.map { "\(q($0.title)),Sold,\($0.quantity),\(m($0.average)),\(m($0.sales))" }
        rows += giveaways.map { "\(q($0.title)),Giveaway,\($0.quantity),0.00,0.00" }
        rows += ["", "\(q("Show")),\(q(show.name))",
                 "\(q("Sales before fees")),,,,\(m(r.before))",
                 "\(q("Fees" + (r.isEstimate ? " (estimate)" : ""))),,,,\(m(r.fees))"]
        if r.charges.total != 0 { rows.append("\(q("Shipping charges (included in fees)")),,,,\(m(r.charges.total))") }
        rows += [
                 "\(q("Sales after fees" + (r.isEstimate ? " (estimate)" : ""))),,,,\(m(r.after))"]
        return rows.joined(separator: "\r\n") + "\r\n"
    }
}

/// Everything known about one show's sales.
public struct Report {
    public var orders: [Order]
    public var items: [String: [OrderItem]] = [:]
    public var analytics: ShowAnalytics?
    public var commission: Commission
    /// What the seller pays on shipments, by shipment id (see Shipment).
    /// Only used for an estimate: Whatnot's own earnings already have it taken off.
    public var shippingCosts: [String: Decimal]?
    /// Signatures and label corrections. Never in Whatnot's own earnings.
    public var charges = ShippingCharges()

    public init(orders: [Order], analytics: ShowAnalytics?, commission: Commission) {
        self.orders = orders
        self.analytics = analytics
        self.commission = commission
    }

    public var sold: [Order] { orders.filter { $0.state == .paid && !$0.isGiveaway } }
    public var giveaways: [Order] { orders.filter { $0.state == .paid && $0.isGiveaway } }
    public var waiting: [Order] { orders.filter { $0.state == .waiting && !$0.isGiveaway } }
    public var failed: [Order] { orders.filter { $0.state == .failed && !$0.isGiveaway } }

    /// Item prices added up, without shipping or sales tax.
    public var orderTotal: Decimal { sold.reduce(0) { $0 + $1.amounts.subtotal.amount } }
    public var currency: String { orders.first?.amounts.subtotal.currency ?? analytics?.sales?.currency ?? "USD" }

    public var isEstimate: Bool { analytics?.totals == nil }
    public var before: Decimal { analytics?.totals?.sales ?? orderTotal }
    /// After fees, before shipping charges: what Whatnot calls the show's earnings.
    public var earnings: Decimal { analytics?.totals?.earnings ?? orderTotal - Fees.estimate(sold, commission: commission) - shipping }
    public var after: Decimal { earnings - charges.total }
    public var fees: Decimal { before - after }

    /// Uses these shipments' costs to the seller for an estimate.
    public mutating func use(_ shipments: [Shipment]?) {
        guard isEstimate, let shipments else { return }
        shippingCosts = shipments.filter { !$0.isCancelled }.reduce(into: [:]) { costs, s in
            if let cost = s.seller_paid_shipping_cost?.amount, cost > 0 { costs[s.id] = cost }
        }
    }

    /// What shipping giveaways cost the seller. It's part of `fees`.
    public var shipping: Decimal {
        if let a = analytics, a.totals != nil { return abs(a.giveaway_spend?.amount ?? 0) }
        guard let costs = shippingCosts else { return 0 }
        let shipments = Set((sold + giveaways).flatMap { items[$0.id] ?? [] }.compactMap(\.shipment_id))
        return shipments.reduce(0) { $0 + (costs[$1] ?? 0) }
    }

    /// Set when Whatnot's own total isn't what the orders add up to.
    public var mismatch: Bool { before != orderTotal }
    public var itemsLoaded: Int { (sold + giveaways).filter { items[$0.id] != nil }.count }
    public var itemsTotal: Int { sold.count + giveaways.count }
}
