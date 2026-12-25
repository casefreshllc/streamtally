import Foundation

/// Asking a running StreamTally for a show's spreadsheet by leaving a file in a folder, for
/// tools that can write files but can't run Mac apps (like Claude's file access).
///
/// Write `Documents/StreamTally Exports/Requests/<name>.json`:
///     {"show": "2026-12-21", "countPacks": true}
/// StreamTally saves the spreadsheet into Documents/StreamTally Exports, then writes
/// `Requests/<name>.result.json` and removes the request. See `Request` and `Response`.
public enum Requests {
    public static var folder: URL { Export.folder.appendingPathComponent("Requests", isDirectory: true) }

    public struct Request: Codable, Equatable {
        /// "latest", a show id, a day ("2026-12-21") or words from the show's title.
        public var show: String
        /// "3x Booster" counts as 3. Default true.
        public var countPacks: Bool?
        /// "Booster #12" and "Booster #13" on one line. Default true.
        public var group: Bool?

        public init(show: String, countPacks: Bool? = nil, group: Bool? = nil) {
            self.show = show
            self.countPacks = countPacks
            self.group = group
        }

        public var options: ListOptions { ListOptions(groupNumbered: group ?? true, countPacks: countPacks ?? true) }
    }

    public struct ShowInfo: Codable, Equatable {
        public var id: String
        public var title: String
        public var start: String       // "2026-12-21 19:28", on this Mac
        public var status: String

        public init(_ s: Show, timeZone: TimeZone = .current) {
            id = s.id
            title = s.name
            start = Export.stamp(s.start, "yyyy-MM-dd HH:mm", timeZone)
            status = s.status
        }
    }

    public struct Response: Codable, Equatable {
        public var ok: Bool
        /// Full path of the saved spreadsheet, and its name in Documents/StreamTally Exports.
        public var csv: String?
        public var file: String?
        public var show: ShowInfo?
        public var salesBeforeFees: String?
        public var fees: String?
        public var salesAfterFees: String?
        /// True until Whatnot finishes the show's numbers (fees are StreamTally's estimate).
        public var estimate: Bool?
        public var error: String?
        /// When no show or more than one matched.
        public var matches: [ShowInfo]?
        public var finished: String?

        public static func failed(_ error: String, matches: [ShowInfo]? = nil) -> Response {
            Response(ok: false, error: error, matches: matches, finished: now())
        }
    }

    static func now() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    static func money(_ d: Decimal) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), NSDecimalNumber(decimal: d).doubleValue)
    }

    /// Requests waiting in `folder`: every .json that isn't a result. One changed in the last
    /// `settle` seconds may still be being written, so it waits for the next look.
    public static func pending(in folder: URL = folder, settle: TimeInterval = 1) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.filter { f in
            guard f.pathExtension.lowercased() == "json", !f.lastPathComponent.lowercased().hasSuffix(".result.json") else { return false }
            let changed = (try? f.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            return Date().timeIntervalSince(changed) >= settle
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func resultURL(for request: URL) -> URL {
        request.deletingPathExtension().appendingPathExtension("result.json")
    }

    /// Does one request: finds the show, saves its spreadsheet into `exports`, and returns
    /// what to write back.
    public static func answer(_ request: Request, api: WhatnotAPI, items: ItemStore, commission: Commission,
                              exports: URL = Export.folder, timeZone: TimeZone = .current) async -> Response {
        do {
            let show: Show
            switch try await Export.find(request.show, api, timeZone: timeZone) {
            case .found(let s):
                show = s
            case .none:
                return .failed("No show matches “\(request.show)”.")
            case .several(let list):
                return .failed("More than one show matches “\(request.show)”. Ask again with one's id.",
                               matches: list.prefix(30).map { ShowInfo($0, timeZone: timeZone) })
            }
            let report = try await Export.report(for: show, api: api, items: items, commission: commission)
            let url = try Export.save(show, report, options: request.options, to: exports)
            return Response(ok: true, csv: url.path, file: url.lastPathComponent, show: ShowInfo(show, timeZone: timeZone),
                            salesBeforeFees: money(report.before), fees: money(report.fees),
                            salesAfterFees: money(report.after), estimate: report.isEstimate, finished: now())
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static let badRequest = "A request needs at least {\"show\": \"latest\"} (or a show id, a day like 2026-12-21, or words from its title)."

    /// Reads a request file, or nil if it isn't one.
    public static func read(_ url: URL) -> Request? {
        guard let data = try? Data(contentsOf: url),
              let r = try? JSONDecoder().decode(Request.self, from: data),
              !r.show.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return r
    }

    /// Writes the answer next to the request and removes the request.
    public static func finish(_ request: URL, with response: Response) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(response).write(to: resultURL(for: request), options: .atomic)
        try? FileManager.default.removeItem(at: request)
    }

    /// Results more than a day old are removed, so the folder doesn't fill up.
    public static func tidy(_ folder: URL = folder, olderThan seconds: TimeInterval = 86400) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        for f in files where f.lastPathComponent.lowercased().hasSuffix(".result.json") {
            let date = (try? f.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? Date()
            if Date().timeIntervalSince(date) > seconds { try? FileManager.default.removeItem(at: f) }
        }
    }
}
