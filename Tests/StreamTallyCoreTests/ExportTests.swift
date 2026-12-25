import XCTest
@testable import StreamTallyCore

final class ExportTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testFileNameHasTheShowsDayAndTime() async throws {
        let show = try await Demo.api().shows(status: "ended").data[0]      // 2026-12-22 00:40 UTC
        XCTAssertEqual(Export.fileName(show, timeZone: utc), "Whatnot sales 2026-12-22 00-40.csv")
        XCTAssertEqual(Export.fileName(show, timeZone: TimeZone(identifier: "America/New_York")!),
                       "Whatnot sales 2026-12-21 19-40.csv")
    }

    func testPickingAShow() async throws {
        let shows = try await Export.shows(Demo.api())
        XCTAssertEqual(shows.count, 2)
        let (newest, older) = (shows[0], shows[1])
        XCTAssertEqual(Export.pick("latest", from: shows), .found(newest))
        XCTAssertEqual(Export.pick(older.id.uppercased(), from: shows), .found(older))
        XCTAssertEqual(Export.pick("2026-12-20", from: shows, timeZone: utc), .found(older))
        XCTAssertEqual(Export.pick("2026-12-19", from: shows, timeZone: utc), .none)
        XCTAssertEqual(Export.pick("pack rips", from: shows), .found(newest))
        XCTAssertEqual(Export.pick("i", from: shows), .several([newest, older]))
        XCTAssertEqual(Export.pick("  ", from: shows), .none)
        let found = try await Export.find("2026-12-22", Demo.api(), timeZone: utc)
        XCTAssertEqual(found, .found(newest))
    }

    func testSavedSpreadsheetMatchesTheExport() async throws {
        let api = Demo.api()
        let show = try await api.shows(status: "ended").data[0]
        let report = try await Export.report(for: show, api: api, items: ItemStore(file: nil), commission: Commission(dec("0.08")))
        XCTAssertEqual(report.itemsLoaded, report.itemsTotal)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Export.save(show, report, options: ListOptions(countPacks: true), to: folder)
        XCTAssertEqual(url.lastPathComponent, Export.fileName(show))
        let data = try Data(contentsOf: url)
        XCTAssertEqual(Array(data.prefix(3)), [0xEF, 0xBB, 0xBF])
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        XCTAssertTrue(text.contains("\"Space Saga Booster - Rip Only\",Sold,6,"))
        XCTAssertTrue(text.contains("\"Sales before fees\",,,,547.00"))
        // Saving again replaces the file.
        XCTAssertEqual(try Export.save(show, report, options: ListOptions(), to: folder), url)
    }

    func testListLine() async throws {
        let show = try await Demo.api().shows(status: "ended").data[1]
        XCTAssertEqual(Export.line(show, timeZone: utc),
                       "\(show.id)\t2026-12-20 00:40\tended\tQuick Afternoon Show")
    }
}
