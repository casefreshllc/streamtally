import Foundation

/// The account's orders, newest first. Whatnot can't list one show's orders, so StreamTally
/// reads back through all of them until it's past the show's start, and remembers what it has
/// read so opening another show doesn't start over.
public actor OrderHistory {
    private let api: WhatnotAPI
    private var orders: [Order] = []
    private var known = Set<String>()
    private var cursor: String?
    private var started = false
    private var startedAt = Date.distantPast
    private var reading: Task<Void, Error>?

    public init(api: WhatnotAPI) { self.api = api }

    /// Orders sold on a show. `progress` gets the date it has read back to.
    /// Reading starts a day before the show, to catch anything bought ahead of time.
    public func orders(show: Show, progress: @escaping @Sendable (Date) -> Void) async throws -> [Order] {
        let back = show.start.addingTimeInterval(-24 * 3600)
        while !isDone(back) {
            try Task.checkCancellation()
            try await readPage()
            if let last = orders.last { progress(last.created_at) }
        }
        return orders.filter { $0.show_id == show.id }
    }

    private func isDone(_ back: Date) -> Bool {
        guard started else { return false }
        if cursor == nil { return true }
        return (orders.last?.created_at ?? .distantFuture) < back
    }

    /// One page at a time, even if two shows are being read at once.
    private func readPage() async throws {
        if let r = reading { return try await r.value }
        let task = Task {
            let page = try await api.orders(cursor: cursor)
            if !started { startedAt = Date() }
            started = true
            orders += page.data.filter { known.insert($0.id).inserted }
            cursor = page.data.isEmpty ? nil : page.next_cursor
        }
        reading = task
        defer { reading = nil }
        try await task.value
    }

    /// True when what was read is recent enough to use as it is.
    public func isFresh(within seconds: Double) -> Bool { started && Date().timeIntervalSince(startedAt) < seconds }
}

/// What was in each order. It never changes, so it's kept on this Mac and a show that was
/// opened before opens right away.
public actor ItemStore {
    private let file: URL?
    private var items: [String: [OrderItem]] = [:]

    public init(file: URL?) {
        self.file = file
        if let f = file, let d = try? Data(contentsOf: f),
           let saved = try? JSONDecoder().decode([String: [OrderItem]].self, from: d) { items = saved }
    }

    public static var defaultFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/StreamTally/items.json")
    }

    public func known(_ ids: [String]) -> [String: [OrderItem]] {
        items.filter { ids.contains($0.key) }
    }

    /// Items for these orders, a few at a time. `progress` gets everything so far.
    /// `withShipments` asks again for saved items that don't say which shipment they're in.
    public func load(_ ids: [String], api: WhatnotAPI, withShipments: Bool = false,
                     progress: @escaping @Sendable ([String: [OrderItem]]) -> Void) async throws -> [String: [OrderItem]] {
        var result = items.filter { Set(ids).contains($0.key) }
        progress(result)
        var missing = ids.filter { id in
            guard let saved = result[id] else { return true }
            return withShipments && saved.contains { $0.shipment_id == nil }
        }.makeIterator()
        defer { save() }
        try await withThrowingTaskGroup(of: (String, [OrderItem]).self) { group in
            func addNext() {
                if let id = missing.next() { group.addTask { (id, try await api.items(order: id)) } }
            }
            for _ in 0..<4 { addNext() }
            while let (id, list) = try await group.next() {
                result[id] = list
                if !list.isEmpty { items[id] = list }
                progress(result)
                addNext()
            }
        }
        return result
    }

    private func save() {
        guard let f = file, let d = try? JSONEncoder().encode(items) else { return }
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: f, options: .atomic)
    }
}
