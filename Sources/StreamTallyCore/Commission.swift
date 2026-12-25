import Foundation

/// A time Whatnot takes less commission from every seller. Whole days, in the seller's time;
/// what counts is when each order was placed, not when the show started.
public struct Promotion: Codable, Equatable {
    public var name: String
    public var from: String             // first day, "2026-12-24"
    public var through: String          // last day, "2026-12-26"
    public var off: Decimal             // percent off the commission: 50 = half
    public var source: String?

    func covers(_ date: Date, _ timeZone: TimeZone) -> Bool {
        let day = Export.stamp(date, "yyyy-MM-dd", timeZone)
        return day >= from && day <= through
    }
}

/// Whatnot's API doesn't say when there's a promotion, so StreamTally keeps a list. It's read
/// from promotions.json in StreamTally's GitHub repo, so a new one doesn't need an update.
public enum Promotions {
    struct File: Codable { var promotions: [Promotion] }

    static let link = URL(string: "https://raw.githubusercontent.com/casefreshllc/streamtally/main/promotions.json")!
    static var saved: URL { ItemStore.defaultFile.deletingLastPathComponent().appendingPathComponent("promotions.json") }

    /// Used until the list has been read once.
    public static let builtIn = [Promotion(name: "50% off commission", from: "2026-12-24", through: "2026-12-26", off: 50)]

    static func read(_ data: Data) -> [Promotion]? {
        guard let list = try? JSONDecoder().decode(File.self, from: data).promotions,
              list.allSatisfy({ $0.from.count == 10 && $0.through.count == 10 && $0.off > 0 && $0.off <= 100 }) else { return nil }
        return list
    }

    /// The last list read, without going online.
    public static func known() -> [Promotion] { (try? Data(contentsOf: saved)).flatMap(read) ?? builtIn }

    /// Reads the current list. Without a connection, the last one read.
    public static func latest() async -> [Promotion] {
        let request = URLRequest(url: link, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let list = read(data) else { return known() }
        try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: saved, options: .atomic)
        return list
    }
}

/// The commission to estimate with.
public struct Commission: Equatable {
    /// The account's normal rate, e.g. 0.075.
    public var rate: Decimal
    /// Set by hand: used as it is, whatever promotions there are.
    public var fixed: Bool
    public var promotions: [Promotion]
    /// Rates set by hand for one show, by show id.
    public var shows: [String: Decimal]
    public var timeZone: TimeZone

    public init(_ rate: Decimal, fixed: Bool = false, promotions: [Promotion] = [], shows: [String: Decimal] = [:],
                timeZone: TimeZone = .current) {
        self.rate = rate
        self.fixed = fixed
        self.promotions = promotions
        self.shows = shows
        self.timeZone = timeZone
    }

    public func on(_ show: String) -> Commission {
        guard let own = shows[show] else { return self }
        var c = self
        c.rate = own
        c.fixed = true
        return c
    }

    /// The promotion an order gets: the best one, if there are several.
    public func promotion(at date: Date) -> Promotion? {
        fixed ? nil : promotions.filter { $0.covers(date, timeZone) }.max { $0.off < $1.off }
    }

    /// What's left of the normal rate at that time: 1, or 0.5 when it's half off.
    func share(at date: Date) -> Decimal { 1 - (promotion(at: date)?.off ?? 0) / 100 }

    public func rate(at date: Date) -> Decimal { rate * share(at: date) }

    /// Whatnot sets each seller's rate again every four weeks, on a Monday, from the first
    /// period on September 21, 2026. The period a date is in.
    public static func period(_ date: Date, _ timeZone: TimeZone = .current) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let first = cal.date(from: DateComponents(year: 2026, month: 9, day: 21))!
        let days = cal.dateComponents([.day], from: first, to: date).day ?? 0
        return Int((Double(days) / 28).rounded(.down))
    }
}
