import Foundation
import StreamTallyCore

/// StreamTally without the window, for Terminal and scripts:
///
///     StreamTally --list-shows [--limit 20]
///     StreamTally --export <show> [--out <folder or file.csv>] [--count-packs | --no-count-packs] [--no-group]
///
/// It uses the token and settings saved by the app, and the same item cache.
enum Command {
    static let help = """
    StreamTally, from Terminal. Uses the Whatnot account connected in the app.

      --list-shows [--limit N]   Your newest shows (20 unless you say), one per line:
                                 id, start, status and title, separated by tabs.

      --export <show>            Saves that show's spreadsheet (.csv), the same as
                                 Export Spreadsheet, and prints where it went.
                                 <show> is "latest", a show id, a day (2026-12-11)
                                 or words from the show's title.
          --out <path>           A folder, or a .csv file. Without it:
                                 Documents/StreamTally Exports
          --count-packs          Count "3x Booster" as 3 of "Booster".
          --no-count-packs       Don't. (Without either, the app's setting.)
          --no-group             Keep "Booster #12" and "Booster #13" apart.

    Exit status: 0 saved, 1 something went wrong, 2 no show or more than one matched
    (the matches are listed: run again with one's id).
    """

    static let flags: Set<String> = ["--export", "--list-shows", "--help"]

    static func isRequested(_ args: [String]) -> Bool { args.dropFirst().contains { flags.contains($0) } }

    final class Box: @unchecked Sendable { var code: Int32 = 0 }

    /// Runs the command and returns the exit status.
    static func run(_ args: [String]) -> Int32 {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.code = await main(Array(args.dropFirst()))
            done.signal()
        }
        done.wait()
        return box.code
    }

    static func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    static func main(_ a: [String]) async -> Int32 {
        func value(_ flag: String) -> String? {
            guard let i = a.firstIndex(of: flag), i + 1 < a.count, !a[i + 1].hasPrefix("--") else { return nil }
            return a[i + 1]
        }
        if a.contains("--help") { print(help); return 0 }

        let api: WhatnotAPI
        let demo = ProcessInfo.processInfo.environment["STREAMTALLY_DEMO"] != nil
        if demo {
            api = Demo.api()
        } else if let token = Keychain.read() ?? Keychain.read(allowPrompt: true), !token.isEmpty {
            api = WhatnotAPI(token: token)
        } else {
            say("No Whatnot account is connected. Open StreamTally and connect it first.")
            return 1
        }

        do {
            if a.contains("--list-shows") {
                let limit = max(1, Int(value("--limit") ?? "") ?? 20)
                let shows = try await Export.shows(api, pages: (limit + 49) / 50)
                for s in shows.prefix(limit) { print(Export.line(s)) }
                return 0
            }

            guard let query = value("--export") else { say(help); return 1 }
            let show: Show
            switch try await Export.find(query, api) {
            case .found(let s):
                show = s
            case .none:
                say("No show matches “\(query)”. See them with: StreamTally --list-shows")
                return 2
            case .several(let list):
                say("More than one show matches “\(query)”. Run again with one of these ids:")
                for s in list.prefix(30) { print(Export.line(s)) }
                return 2
            }

            let saved = UserDefaults.standard
            let options = ListOptions(
                groupNumbered: a.contains("--no-group") ? false : (saved.object(forKey: "groupNumbered") as? Bool ?? true),
                countPacks: a.contains("--count-packs") ? true
                    : a.contains("--no-count-packs") ? false : saved.bool(forKey: "countPacks"))

            say("\(show.name) (\(Export.line(show).split(separator: "\t")[1]))")
            let items = ItemStore(file: demo ? nil : ItemStore.defaultFile)
            let report = try await Export.report(for: show, api: api, items: items,
                                                 commission: commission(saved)) { say($0) }

            let url: URL
            if let out = value("--out") {
                let path = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
                var isFolder: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path.path, isDirectory: &isFolder)
                if path.pathExtension.lowercased() == "csv" && !(exists && isFolder.boolValue) {
                    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try Export.data(show, report, options: options).write(to: path, options: .atomic)
                    url = path
                } else {
                    url = try Export.save(show, report, options: options, to: path)
                }
            } else {
                url = try Export.save(show, report, options: options)
            }
            print(url.path)
            say("Sales before fees \(report.before), after fees \(report.after)\(report.isEstimate ? " (estimate)" : "")")
            return 0
        } catch {
            say(error.localizedDescription)
            return 1
        }
    }

    /// Commissions set for one show, saved as percentages.
    static func shows(_ saved: UserDefaults) -> [String: Decimal] {
        (saved.dictionary(forKey: "showCommissions") as? [String: Double] ?? [:]).mapValues { rounded(Decimal($0) / 100, 5) }
    }

    /// The commission for estimates: the one set in Settings, else the one learned from a
    /// finished show, else Whatnot's standard rate. The same as the app uses.
    static func commission(_ saved: UserDefaults) -> Commission {
        if saved.bool(forKey: "customCommission") {
            let percent = saved.object(forKey: "commissionPercent") as? Double ?? 8
            return Commission(rounded(Decimal(percent) / 100, 5), fixed: true, shows: shows(saved))
        }
        let rate = Decimal(string: saved.string(forKey: "normalCommission") ?? "",
                           locale: Locale(identifier: "en_US_POSIX")) ?? Fees.standardCommission
        return Commission(rate, promotions: Promotions.known(), shows: shows(saved))
    }
}
