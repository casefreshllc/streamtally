import XCTest
@testable import StreamTallyCore

final class RequestsTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func temp() throws -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: f) }
        return f
    }

    func testARequestGetsItsSpreadsheetAndAnAnswer() async throws {
        let exports = try temp(), requests = exports.appendingPathComponent("Requests")
        try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
        let file = requests.appendingPathComponent("claude-1.json")
        try Data(#"{"show": "2026-12-22"}"#.utf8).write(to: file)

        XCTAssertEqual(Requests.pending(in: requests, settle: 0).map(\.lastPathComponent), ["claude-1.json"])
        XCTAssertEqual(Requests.pending(in: requests, settle: 60), [])       // just written: wait
        let request = try XCTUnwrap(Requests.read(file))
        XCTAssertEqual(request.options, ListOptions(groupNumbered: true, countPacks: true))

        let response = await Requests.answer(request, api: Demo.api(), items: ItemStore(file: nil),
                                             commission: Commission(dec("0.08")), exports: exports, timeZone: utc)
        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertEqual(response.salesBeforeFees, "547.00")
        XCTAssertEqual(response.estimate, true)
        XCTAssertEqual(response.show?.title, "🔥 Pack Rips & Giveaways 🔥")
        let csv = try String(contentsOfFile: try XCTUnwrap(response.csv), encoding: .utf8)
        XCTAssertTrue(csv.contains("\"Space Saga Booster - Rip Only\",Sold,6,"))

        try Requests.finish(file, with: response)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(Requests.pending(in: requests, settle: 0), [])        // the result isn't a request
        let saved = try JSONDecoder().decode(Requests.Response.self,
                                             from: Data(contentsOf: requests.appendingPathComponent("claude-1.result.json")))
        XCTAssertEqual(saved, response)
    }

    func testUnclearRequestsAreAnswered() async throws {
        let several = await Requests.answer(Requests.Request(show: "i"), api: Demo.api(), items: ItemStore(file: nil),
                                            commission: Commission(dec("0.08")), exports: try temp())
        XCTAssertFalse(several.ok)
        XCTAssertEqual(several.matches?.count, 2)
        let none = await Requests.answer(Requests.Request(show: "nothing like this"), api: Demo.api(),
                                         items: ItemStore(file: nil), commission: Commission(dec("0.08")), exports: try temp())
        XCTAssertFalse(none.ok)
        XCTAssertNil(none.matches)

        let bad = try temp().appendingPathComponent("x.json")
        try Data("not json".utf8).write(to: bad)
        XCTAssertNil(Requests.read(bad))
        try Data(#"{"show": " "}"#.utf8).write(to: bad)
        XCTAssertNil(Requests.read(bad))
        try Data(#"{"show": "latest", "countPacks": false}"#.utf8).write(to: bad)
        XCTAssertEqual(Requests.read(bad)?.options.countPacks, false)
    }
}
