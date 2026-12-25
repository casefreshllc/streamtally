import AppKit
import StreamTallyCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var shows: [Show] = []
    @Published var moreShows: String?           // cursor of the next page of past shows
    @Published var selection: Show.ID? { didSet { if selection != oldValue { open() } } }
    @Published var report: Report?
    @Published var activity: String?            // what's being loaded, or nil
    @Published var showsError: String?
    @Published var reportError: String?
    @Published var loadingShows = false
    @Published var connecting = false           // the "Connect Whatnot" sheet
    @Published var connected = false
    @Published var notice: String?              // e.g. where a spreadsheet was saved

    @AppStorage("groupNumbered") var groupNumbered = true
    @AppStorage("countPacks") var countPacks = false
    @AppStorage("customCommission") var customCommission = false
    @AppStorage("commissionPercent") var commissionPercent = 8.0
    @AppStorage("normalCommission") var learnedCommission = ""      // e.g. "0.075", without promotions
    @AppStorage("normalCommissionFrom") var learnedFrom = ""        // the show it came from
    @Published var promotions = Promotions.known()
    @Published var showCommissions = UserDefaults.standard.dictionary(forKey: "showCommissions") as? [String: Double] ?? [:] {
        didSet { UserDefaults.standard.set(showCommissions, forKey: "showCommissions"); commissionChanged() }
    }
    @AppStorage("answerRequests") var answerRequests = true          // see Requests in StreamTallyCore

    let demo = ProcessInfo.processInfo.environment["STREAMTALLY_DEMO"] != nil
    private var api: WhatnotAPI?
    private var history: OrderHistory?
    private let items: ItemStore
    private var opened: [Show.ID: Report] = [:]  // finished this session
    private var task: Task<Void, Never>?
    private var showsTask: Task<Void, Never>?

    init() {
        items = ItemStore(file: demo ? nil : ItemStore.defaultFile)
        if demo {
            use(Demo.api())
        } else if let token = Keychain.read() ?? Keychain.read(allowPrompt: true), !token.isEmpty {
            use(WhatnotAPI(token: token))
        } else {
            connecting = true
        }
        if !demo { Task { await loadPromotions() } }
        if !demo || !(ProcessInfo.processInfo.environment["STREAMTALLY_EXPORTS_DIR"] ?? "").isEmpty { startRequests() }
    }

    // MARK: requests left in Documents/StreamTally Exports/Requests

    private var requestTimer: Timer?
    private var answering = false

    /// Looks for request files every 2 seconds while StreamTally is open.
    private func startRequests() {
        try? FileManager.default.createDirectory(at: Requests.folder, withIntermediateDirectories: true)
        Requests.tidy()
        requestTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkRequests() }
        }
    }

    private func checkRequests() {
        guard answerRequests, !answering, let next = Requests.pending().first else { return }
        answering = true
        let api = self.api, items = self.items, commission = self.commission
        Task {
            let response: Requests.Response
            if let request = Requests.read(next) {
                if let api {
                    response = await Requests.answer(request, api: api, items: items, commission: commission)
                } else {
                    response = .failed("StreamTally isn't connected to Whatnot. Open it and connect your account.")
                }
            } else {
                response = .failed(Requests.badRequest)
            }
            try? Requests.finish(next, with: response)
            if response.ok, let file = response.file { notice = "Saved “\(file)” in Documents/StreamTally Exports, as requested" }
            answering = false
        }
    }

    var show: Show? { shows.first { $0.id == selection } }
    var options: ListOptions { ListOptions(groupNumbered: groupNumbered, countPacks: countPacks) }

    /// The account's normal rate, as learned.
    var normalCommission: Decimal {
        Decimal(string: learnedCommission, locale: Locale(identifier: "en_US_POSIX")) ?? Fees.standardCommission
    }

    var commission: Commission {
        let shows = showCommissions.mapValues { rounded(Decimal($0) / 100, 5) }
        if customCommission { return Commission(rounded(Decimal(commissionPercent) / 100, 5), fixed: true, shows: shows) }
        return Commission(normalCommission, promotions: promotions, shows: shows)
    }

    private func loadPromotions() async {
        let list = await Promotions.latest()
        if list != promotions {
            promotions = list
            commissionChanged()
        }
    }

    // MARK: connecting

    private func use(_ api: WhatnotAPI) {
        self.api = api
        history = OrderHistory(api: api)
        opened = [:]
        connected = true
        loadShows()
    }

    func connect(token: String) throws {
        guard Keychain.save(token) else {
            throw WhatnotError(message: "The token couldn't be saved in your Mac's Keychain.")
        }
        selection = nil
        shows = []
        report = nil
        use(WhatnotAPI(token: token))
    }

    func disconnect() {
        Keychain.delete()
        task?.cancel()
        showsTask?.cancel()
        api = nil
        history = nil
        opened = [:]
        connected = false
        shows = []
        moreShows = nil
        selection = nil
        report = nil
        connecting = true
    }

    // MARK: the list of shows

    func loadShows() {
        guard let api else { return }
        showsTask?.cancel()
        loadingShows = true
        showsError = nil
        showsTask = Task {
            do {
                var found: [Show] = []
                for status in ["live", "stopped"] { found += try await api.shows(status: status).data }
                let past = try await api.shows(status: "ended")
                try Task.checkCancellation()
                set(found + past.data)
                moreShows = past.next_cursor
                if selection == nil { selection = shows.first?.id }
            } catch {
                if Task.isCancelled { return }
                showsError = error.localizedDescription
            }
            loadingShows = false
        }
    }

    func loadMoreShows() {
        guard let api, let cursor = moreShows, !loadingShows else { return }
        loadingShows = true
        showsTask = Task {
            do {
                let page = try await api.shows(status: "ended", cursor: cursor)
                try Task.checkCancellation()
                set(shows + page.data)
                moreShows = page.next_cursor
            } catch {
                if Task.isCancelled { return }
                showsError = error.localizedDescription
            }
            loadingShows = false
        }
    }

    private func set(_ list: [Show]) {
        var seen = Set<String>()
        shows = list.filter { seen.insert($0.id).inserted }.sorted { $0.start > $1.start }
    }

    // MARK: one show

    func refresh() {
        guard let api else { return }
        history = OrderHistory(api: api)
        opened = [:]
        if !demo { Task { await loadPromotions() } }
        loadShows()
        open()
    }

    func open() {
        task?.cancel()
        notice = nil
        reportError = nil
        activity = nil
        guard let api, let show else { report = nil; return }
        if let done = opened[show.id], !show.isLive {
            report = done
            if done.isEstimate { task = Task { await waitForTotals(show, api, first: 0) } }
            return
        }
        report = nil
        activity = "Finding this show's orders…"
        task = Task {
            do {
                try await load(show, api)
            } catch {
                if Task.isCancelled { return }
                reportError = error.localizedDescription
            }
            if Task.isCancelled { return }
            activity = nil
            if reportError == nil { await waitForTotals(show, api) }
        }
    }

    /// Whatnot's API has no totals until a while after a show ends. Asks again every few
    /// minutes while the show is open, and swaps its numbers in for the estimate.
    private func waitForTotals(_ show: Show, _ api: WhatnotAPI, first: Double = 180) async {
        var pause = first
        while report?.isEstimate == true, !show.isLive {
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            if Task.isCancelled { return }
            pause = 180
            guard let a = try? await api.analytics(show: show.id), !Task.isCancelled else { continue }
            if a.calculation_status == "WILL_NOT_BE_CALCULATED" { return }
            guard a.totals != nil, selection == show.id else { continue }
            report?.analytics = a
            if let orders = report?.orders { learn(orders, a, show) }
            opened[show.id] = report
            notice = "Whatnot's own numbers are in for this show"
        }
    }

    private func load(_ show: Show, _ api: WhatnotAPI) async throws {
        // Orders read a while ago may be missing new sales or cancellations.
        if let h = history, await !h.isFresh(within: show.isLive ? 5 : 600) { history = OrderHistory(api: api) }
        guard let history else { return }

        var analytics: ShowAnalytics?
        do {
            analytics = try await api.analytics(show: show.id)
        } catch let e as WhatnotError where e.status == 404 {}     // none for this show: estimate
        let orders = try await history.orders(show: show) { date in
            Task { @MainActor [weak self] in
                guard let self, self.selection == show.id, self.report == nil, self.activity != nil else { return }
                self.activity = "Finding this show's orders… back to \(date.formatted(date: .abbreviated, time: .omitted))"
            }
        }
        try Task.checkCancellation()
        // The totals are known now; what each order was takes a little longer.
        report = Report(orders: orders, analytics: analytics, commission: commission.on(show.id))
        if let analytics { learn(orders, analytics, show) }

        let wanted = orders.filter { $0.state == .paid }.map(\.id)
        activity = "Checking shipping charges…"
        let shipments = try await api.recentShipments(show, estimate: analytics?.totals == nil)
        try Task.checkCancellation()
        report?.use(shipments)
        let charges = try await api.shippingCharges(show: show, orders: orders, shipments: shipments)
        try Task.checkCancellation()
        report?.charges = charges
        let needShipments = report?.shippingCosts != nil
        let all = try await items.load(wanted, api: api, withShipments: needShipments) { found in
            Task { @MainActor [weak self] in
                guard let self, self.selection == show.id, found.count > (self.report?.items.count ?? 0) else { return }
                self.report?.items = found
                if found.count < wanted.count { self.activity = "Loading items… \(found.count) of \(wanted.count) orders" }
            }
        }
        try Task.checkCancellation()
        report?.items = all

        if analytics?.totals == nil && !customCommission {
            activity = "Checking your current commission rate…"
            try await learnFromLatest(api, history)
            try Task.checkCancellation()
            report?.commission = commission.on(show.id)
        }
        opened[show.id] = report
    }

    /// Remember the commission from this show, if it's the newest one looked at so far.
    private func learn(_ orders: [Order], _ a: ShowAnalytics, _ show: Show) {
        guard let rate = Fees.learnCommission(orders, a, promotions: Commission(0, promotions: promotions)) else { return }
        let from = shows.first { $0.id == learnedFrom }
        // A sudden big drop is a promotion that isn't on the list, not the seller's normal rate.
        if let from, show.start.timeIntervalSince(from.start) < 28 * 86400, rate < normalCommission * 7 / 10 { return }
        if from == nil || show.start >= from!.start {
            learnedCommission = "\(rate)"
            learnedFrom = show.id
        }
    }

    /// For a show Whatnot hasn't finished with: get the commission from the newest one it has.
    private func learnFromLatest(_ api: WhatnotAPI, _ history: OrderHistory) async throws {
        for s in shows.filter({ $0.status == "ended" }).prefix(6) {
            let a = try await api.analytics(show: s.id)
            guard a.totals != nil else { continue }
            if s.id == learnedFrom { return }
            let orders = try await history.orders(show: s) { _ in }
            if Fees.learnCommission(orders, a, promotions: Commission(0, promotions: promotions)) != nil { learn(orders, a, s); return }
        }
    }

    func commissionChanged() {
        if let id = selection { report?.commission = commission.on(id) }
        opened = [:]
    }

    // MARK: saving a spreadsheet

    func export() {
        guard let show, let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = Export.fileName(show)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Export.data(show, report, options: options).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Saves into Documents/StreamTally Exports without asking where.
    func saveToFolder() {
        guard let show, let report else { return }
        do {
            let url = try Export.save(show, report, options: options)
            notice = "Saved “\(url.lastPathComponent)” in Documents/StreamTally Exports"
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
