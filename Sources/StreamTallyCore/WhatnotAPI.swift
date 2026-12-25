import Foundation

public struct WhatnotError: LocalizedError {
    public let status: Int          // 0 = couldn't reach Whatnot
    public let message: String
    public var errorDescription: String? { message }
    public init(status: Int = 0, message: String) {
        self.status = status
        self.message = message
    }
}

/// Reads from Whatnot's Seller API. The one thing StreamTally sends is a request for the
/// financial report (see Charges.swift); it never changes anything on the account.
public final class WhatnotAPI: @unchecked Sendable {
    public typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let base = "https://api.whatnot.com/seller-api/rest/v2"
    public static let tokenPage = URL(string: "https://www.whatnot.com/dashboard/developer?tab=tokens")!

    private let token: String
    private let transport: Transport
    private let pace: Pace
    private let retryDelay: Double

    /// `perSecond` is only the starting speed: Whatnot says in every answer how many requests
    /// a second it allows, and StreamTally follows that.
    public init(token: String, perSecond: Double = 2, retryDelay: Double = 1, transport: Transport? = nil) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pace = Pace(perSecond: perSecond)
        self.retryDelay = retryDelay
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    /// Spaces requests out so they stay just under the limit.
    actor Pace {
        private var gap: Double
        private var next = 0.0

        init(perSecond: Double) { gap = Self.gap(perSecond) }

        static func gap(_ perSecond: Double) -> Double { perSecond > 0 ? 1.1 / perSecond : 0 }

        func turn() async throws {
            let now = ProcessInfo.processInfo.systemUptime
            let mine = max(now, next)
            next = mine + gap
            if mine > now { try await Task.sleep(nanoseconds: UInt64((mine - now) * 1_000_000_000)) }
        }

        func follow(_ perSecond: Double) { gap = Self.gap(perSecond) }

        func hold(_ seconds: Double) {
            next = max(next, ProcessInfo.processInfo.systemUptime + seconds)
        }
    }

    /// "2, 2;w=1" -> 2 requests a second.
    static func perSecond(_ header: String) -> Double? {
        guard let policy = header.split(separator: ",").last else { return nil }
        let parts = policy.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, let count = Double(first), count > 0 else { return nil }
        let window = parts.first { $0.hasPrefix("w=") }.flatMap { Double($0.dropFirst(2)) } ?? 1
        return window > 0 ? count / window : nil
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = f.date(from: text) { return date }
            f.formatOptions = [.withInternetDateTime]
            if let date = f.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
        }
        return d
    }()

    func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], body: Data? = nil) async throws -> T {
        var parts = URLComponents(string: Self.base + path)!
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("StreamTally (Mac)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        var attempt = 0
        while true {
            attempt += 1
            try await pace.turn()
            let data: Data, response: HTTPURLResponse
            do {
                (data, response) = try await transport(request)
            } catch {
                try Task.checkCancellation()
                if attempt < 3 { await pace.hold(retryDelay * Double(attempt)); continue }
                throw WhatnotError(status: 0, message: "Couldn't reach Whatnot. Check your internet connection.")
            }
            if let limit = response.value(forHTTPHeaderField: "RateLimit-Limit"), let n = Self.perSecond(limit) {
                await pace.follow(n)
            }
            switch response.statusCode {
            case 200..<300:
                do {
                    return try Self.decoder.decode(T.self, from: data)
                } catch {
                    throw WhatnotError(status: response.statusCode,
                                       message: "Whatnot sent an answer StreamTally couldn't read (\(path)).")
                }
            case 401:
                throw WhatnotError(status: 401, message: "Whatnot didn't accept the token. It may be mistyped, expired or deleted.")
            case 403:
                throw WhatnotError(status: 403, message: "The token doesn't have permission for this. "
                                   + "It needs read access to orders, shows and reports.")
            case 429 where attempt < 8:
                let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 1
                await pace.hold(max(wait, 1) * retryDelay * Double(attempt))
            case 500... where attempt < 3:
                await pace.hold(retryDelay * Double(attempt))
            default:
                throw WhatnotError(status: response.statusCode,
                                   message: "Whatnot answered with an error (\(response.statusCode)). Try again in a moment.")
            }
        }
    }

    public func me() async throws -> User { try await get("/users/me") }

    public func shows(status: String, cursor: String? = nil) async throws -> Page<Show> {
        var q = ["status": status, "limit": "50", "reverse": "true"]
        q["cursor"] = cursor
        return try await get("/shows", q)
    }

    public func orders(cursor: String? = nil) async throws -> Page<Order> {
        var q = ["limit": "50", "reverse": "true"]
        q["cursor"] = cursor
        return try await get("/orders", q)
    }

    public func items(order id: String) async throws -> [OrderItem] {
        var all: [OrderItem] = [], cursor: String?
        repeat {
            var q = ["limit": "50"]
            q["cursor"] = cursor
            let page: Page<OrderItem> = try await get("/orders/\(id)/items", q)
            all += page.data
            cursor = page.next_cursor
        } while cursor != nil
        return all
    }

    /// Shipments made since `date`. nil when the token isn't allowed to read shipments.
    public func shipments(since date: Date) async throws -> [Shipment]? {
        var all: [Shipment] = [], cursor: String?
        repeat {
            var q = ["limit": "50", "reverse": "true"]
            q["cursor"] = cursor
            let page: Page<Shipment>
            do {
                page = try await get("/shipments", q)
            } catch let e as WhatnotError where e.status == 403 { return nil }
            all += page.data
            guard let oldest = page.data.last?.created_at, oldest >= date else { break }
            cursor = page.next_cursor
        } while cursor != nil
        return all.filter { $0.created_at >= date }
    }

    func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * retryDelay * 1_000_000_000)) }

    /// Fetches a link Whatnot gave (a report). It's already signed, so the token isn't sent.
    func download(_ link: URL) async throws -> Data {
        let answer: (Data, HTTPURLResponse)
        do {
            answer = try await transport(URLRequest(url: link, timeoutInterval: 60))
        } catch {
            try Task.checkCancellation()
            throw WhatnotError(message: "Whatnot's financial report couldn't be downloaded.")
        }
        guard answer.1.statusCode == 200 else { throw WhatnotError(message: "Whatnot's financial report couldn't be downloaded.") }
        return answer.0
    }

    public func analytics(show id: String) async throws -> ShowAnalytics { try await get("/analytics/shows/\(id)") }

    /// Checks a token can do everything StreamTally needs. Returns the account's username.
    public func check() async throws -> String {
        _ = try await orders()
        let ended = try await shows(status: "ended")
        if let show = ended.data.first { _ = try await analytics(show: show.id) }
        let user = try? await me()
        return user?.username ?? user?.display_name ?? "your account"
    }
}
