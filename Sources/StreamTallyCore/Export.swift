import Foundation

/// Saving a show's spreadsheet without going through the save window: the
/// "Save to Exports Folder" menu item, and `StreamTally --export <show>` in Terminal.
public enum Export {
    /// Documents/StreamTally Exports (STREAMTALLY_EXPORTS_DIR, for the build's tests, moves it).
    public static var folder: URL {
        if let dir = ProcessInfo.processInfo.environment["STREAMTALLY_EXPORTS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/StreamTally Exports", isDirectory: true)
    }

    /// "Whatnot sales 2026-12-11 21-55.csv": the show's day and start time on this Mac, so two
    /// shows on the same day get their own files.
    public static func fileName(_ show: Show, timeZone: TimeZone = .current) -> String {
        "Whatnot sales \(stamp(show.start, "yyyy-MM-dd HH-mm", timeZone)).csv"
    }

    static func stamp(_ date: Date, _ format: String, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f.string(from: date)
    }

    /// The spreadsheet's bytes, the same as Export Spreadsheet saves.
    public static func data(_ show: Show, _ report: Report, options: ListOptions) -> Data {
        let text = Tally.csv(show, report,
                             sold: Tally.lines(report.sold, items: report.items, options: options),
                             giveaways: Tally.lines(report.giveaways, items: report.items, options: options))
        return Data(("\u{FEFF}" + text).utf8)      // the mark makes Excel read emoji right
    }

    /// Writes the spreadsheet into `folder` (made if needed) and returns where it went.
    /// A show saved again replaces its earlier file.
    @discardableResult
    public static func save(_ show: Show, _ report: Report, options: ListOptions, to folder: URL = folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(show))
        try data(show, report, options: options).write(to: url, options: .atomic)
        return url
    }

    // MARK: finding a show by what someone typed

    public enum Match: Equatable {
        case found(Show)
        case none
        case several([Show])
    }

    /// `query` is "latest", a show's id, a day ("2026-12-11", the show's day on this Mac) or
    /// words from the show's title. `shows` newest first.
    public static func pick(_ query: String, from shows: [Show], timeZone: TimeZone = .current) -> Match {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = shows.sorted { $0.start > $1.start }
        func result(_ list: [Show]) -> Match {
            list.isEmpty ? .none : list.count == 1 ? .found(list[0]) : .several(list)
        }
        if q.isEmpty { return .none }
        if ["latest", "last", "newest"].contains(q.lowercased()) { return sorted.first.map { .found($0) } ?? .none }
        if let s = sorted.first(where: { $0.id.caseInsensitiveCompare(q) == .orderedSame }) { return .found(s) }
        if isDay(q) { return result(sorted.filter { stamp($0.start, "yyyy-MM-dd", timeZone) == q }) }
        return result(sorted.filter { $0.name.localizedCaseInsensitiveContains(q) })
    }

    static func isDay(_ q: String) -> Bool { q.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }

    /// Live and stopped shows, then past ones, newest first. Past shows come 50 at a time:
    /// `pages` of them, or for a day, back past that day.
    public static func shows(_ api: WhatnotAPI, pages: Int = 4, backTo day: Date? = nil) async throws -> [Show] {
        var found: [Show] = []
        for status in ["live", "stopped"] { found += try await api.shows(status: status).data }
        var cursor: String?
        var read = 0
        repeat {
            let page = try await api.shows(status: "ended", cursor: cursor)
            found += page.data
            cursor = page.data.isEmpty ? nil : page.next_cursor
            read += 1
            if let day {
                if let oldest = page.data.map(\.start).min(), oldest < day { break }
                if read >= 60 { break }              // 3,000 shows is far enough
            } else if read >= pages { break }
        } while cursor != nil
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }.sorted { $0.start > $1.start }
    }

    /// Finds the show `query` names, reading back through past shows as far as it needs to.
    public static func find(_ query: String, _ api: WhatnotAPI, timeZone: TimeZone = .current) async throws -> Match {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var back: Date?
        if isDay(q) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd"
            back = f.date(from: q)
        }
        let list = try await shows(api, pages: 4, backTo: back)
        return pick(q, from: list, timeZone: timeZone)
    }

    /// Everything StreamTally shows for one show, with every order's items loaded.
    /// `progress` gets short lines about what it's doing.
    public static func report(for show: Show, api: WhatnotAPI, items: ItemStore, commission: Commission, now: Date = Date(),
                              progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Report {
        var analytics: ShowAnalytics?
        do {
            analytics = try await api.analytics(show: show.id)
        } catch let e as WhatnotError where e.status == 404 {}     // none for this show: estimate
        progress("Finding this show's orders…")
        let orders = try await OrderHistory(api: api).orders(show: show) { date in
            progress("Finding this show's orders… back to \(stamp(date, "yyyy-MM-dd", .current))")
        }
        var report = Report(orders: orders, analytics: analytics, commission: commission.on(show.id))
        let wanted = orders.filter { $0.state == .paid }.map(\.id)
        progress("Checking shipping charges…")
        let shipments = try await api.recentShipments(show, estimate: report.isEstimate, now: now)
        report.use(shipments)
        report.charges = try await api.shippingCharges(show: show, orders: orders, shipments: shipments, now: now)
        progress("Loading items for \(wanted.count) orders…")
        report.items = try await items.load(wanted, api: api, withShipments: report.shippingCosts != nil) { _ in }
        return report
    }

    /// One line per show for `--list-shows`: id, start, status and title, separated by tabs.
    public static func line(_ show: Show, timeZone: TimeZone = .current) -> String {
        [show.id, stamp(show.start, "yyyy-MM-dd HH:mm", timeZone), show.status, show.name].joined(separator: "\t")
    }
}
