import StreamTallyCore
import SwiftUI

func dollars(_ d: Decimal, _ currency: String) -> String { d.formatted(.currency(code: currency)) }

struct MainView: View {
    @EnvironmentObject var m: AppModel
    @State private var settingCommission = false

    var body: some View {
        NavigationSplitView {
            ShowList().navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 380)
        } detail: {
            detail
                .safeAreaInset(edge: .top, spacing: 0) { UpdateBanner() }
                .navigationTitle(m.show?.name ?? "StreamTally")
                .navigationSubtitle(m.show?.start.formatted(date: .complete, time: .shortened) ?? "")
                .toolbar {
                    Button { m.export() } label: { Label("Export Spreadsheet", systemImage: "square.and.arrow.up") }
                        .help("Save this show's items and totals as a spreadsheet (.csv)")
                        .disabled(m.report == nil || m.activity != nil)
                    Button { m.saveToFolder() } label: { Label("Save to Exports Folder", systemImage: "tray.and.arrow.down") }
                        .help("Save the spreadsheet in Documents/StreamTally Exports, without asking where")
                        .disabled(m.report == nil || m.activity != nil)
                    Button { settingCommission = true } label: { Label("Commission", systemImage: "percent") }
                        .help("Set the commission for this show, while its fees are an estimate")
                        .disabled(m.report?.isEstimate != true)
                        .popover(isPresented: $settingCommission) {
                            if let show = m.show { ShowCommission(show: show).environmentObject(m) }
                        }
                    Button { m.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .help("Get the latest sales from Whatnot")
                        .disabled(!m.connected)
                }
        }
        .sheet(isPresented: $m.connecting) { ConnectView().environmentObject(m) }
    }

    @ViewBuilder private var detail: some View {
        if !m.connected {
            ContentUnavailableView {
                Label("Connect your Whatnot account", systemImage: "link")
            } actions: {
                Button("Connect…") { m.connecting = true }
            }
        } else if let e = m.reportError {
            ContentUnavailableView {
                Label("Couldn't load this show", systemImage: "exclamationmark.triangle")
            } description: {
                Text(e)
            } actions: {
                Button("Try Again") { m.open() }
                Button("Change Token…") { m.connecting = true }
            }
        } else if let r = m.report {
            ReportView(report: r)
        } else if let a = m.activity {
            VStack(spacing: 12) {
                ProgressView()
                Text(a).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Pick a show", systemImage: "list.bullet.rectangle",
                                   description: Text("Choose one of your shows on the left."))
        }
    }
}

struct ShowList: View {
    @EnvironmentObject var m: AppModel
    @State private var search = ""

    private var shows: [Show] {
        search.isEmpty ? m.shows : m.shows.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List(selection: $m.selection) {
            ForEach(shows) { s in
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.name).lineLimit(2)
                    HStack(spacing: 6) {
                        if s.isLive {
                            Text("LIVE").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.red, in: Capsule())
                        }
                        Text(s.start.formatted(.dateTime.weekday().month().day().year().hour().minute()))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
                .tag(s.id)
            }
            if let e = m.showsError {
                Text(e).font(.callout).foregroundStyle(.red)
                Button("Try Again") { m.loadShows() }
            } else if m.loadingShows {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if m.moreShows != nil {
                Button("Load older shows") { m.loadMoreShows() }.buttonStyle(.link)
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search shows")
    }
}

struct Tile: View {
    let title: String, value: String, note: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

func percent(_ d: Decimal) -> String { d.formatted(.percent.precision(.fractionLength(0...3))) }

/// Sets the commission for one show, for when Whatnot charged something out of the ordinary.
struct ShowCommission: View {
    @EnvironmentObject var m: AppModel
    let show: Show
    @State private var value = 0.0

    private var own: Binding<Bool> {
        Binding(get: { m.showCommissions[show.id] != nil },
                set: { m.showCommissions[show.id] = $0 ? value : nil })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Commission for this show").font(.headline)
            Picker("", selection: own) {
                Text("Automatic").tag(false)
                Text("Set it myself").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if m.showCommissions[show.id] != nil {
                HStack {
                    TextField("", value: $value, format: .number.precision(.fractionLength(0...3)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("%")
                }
            }
            Text("Automatic is your normal rate (\(percent(m.normalCommission))), less any Whatnot promotion when each item sold. "
                 + "Once Whatnot finishes the show, its own numbers are used instead.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 280)
        .onAppear { value = m.showCommissions[show.id] ?? NSDecimalNumber(decimal: m.normalCommission * 100).doubleValue }
        .onChange(of: value) { if m.showCommissions[show.id] != nil { m.showCommissions[show.id] = min(max(value, 0), 100) } }
    }
}

struct ReportView: View {
    @EnvironmentObject var m: AppModel
    let report: Report
    @State private var giveaways = false
    @State private var search = ""
    @State private var order = [KeyPathComparator(\ItemLine.sales, order: .reverse)]

    private func plural(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }

    var body: some View {
        let r = report, cur = report.currency
        let sold = Tally.lines(r.sold, items: r.items, options: m.options)
        let free = Tally.lines(r.giveaways, items: r.items, options: m.options)
        let shown = (giveaways ? free : sold)
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
            .sorted(using: order)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Tile(title: "Sales before fees", value: dollars(r.before, cur), note: "Item prices, without shipping or tax")
                Tile(title: r.isEstimate ? "Fees (estimate)" : "Fees", value: dollars(r.fees, cur), note: feeNote)
                Tile(title: r.isEstimate ? "After fees (estimate)" : "Sales after fees",
                     value: dollars(r.after, cur),
                     note: afterNote, color: .green)
                Tile(title: "Items sold",
                     value: r.itemsLoaded < r.itemsTotal ? "…" : sold.reduce(0) { $0 + $1.quantity }.formatted(),
                     note: plural(r.sold.count, "order"))
            }
            .fixedSize(horizontal: false, vertical: true)       // all as tall as the tallest

            HStack {
                Picker("", selection: $giveaways) {
                    Text("Sold").tag(false)
                    Text("Giveaways (\(r.giveaways.count))").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Toggle("Group numbered items", isOn: $m.groupNumbered)
                    .help("Puts “Booster #12” and “Booster #13” on one line")
                Toggle("Count packs", isOn: $m.countPacks)
                    .help("Counts one “3x Booster” as 3 of “Booster”")
                Spacer()
                TextField("Search items", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            .toggleStyle(.checkbox)

            Table(shown, sortOrder: $order) {
                TableColumn("Item", value: \.title) { Text($0.title).help($0.title) }
                TableColumn("Quantity", value: \.quantity) { Text($0.quantity.formatted()).monospacedDigit() }
                    .width(min: 60, ideal: 80, max: 110)
                TableColumn("Average price", value: \.average) { Text(dollars($0.average, cur)).monospacedDigit() }
                    .width(min: 80, ideal: 100, max: 140)
                TableColumn("Sales", value: \.sales) { Text(dollars($0.sales, cur)).monospacedDigit() }
                    .width(min: 80, ideal: 100, max: 140)
            }
            .overlay {
                if shown.isEmpty && m.activity == nil {
                    Text(search.isEmpty ? (giveaways ? "No giveaways on this show" : "Nothing sold on this show")
                                        : "No items match your search")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if let a = m.activity {
                    ProgressView().controlSize(.small)
                    Text(a).monospacedDigit()
                } else if let n = m.notice {
                    Image(systemName: "checkmark.circle")
                    Text(n)
                }
                Spacer()
                Text(leftOut).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).foregroundStyle(.secondary).frame(minHeight: 16)
        }
        .padding(18)
    }

    private var feeNote: String {
        let r = report
        guard r.before > 0 else { return " " }
        let share = (r.fees / r.before).formatted(.percent.precision(.fractionLength(1)))
        var shipping = r.shipping > 0 ? " + \(dollars(r.shipping, r.currency)) giveaway shipping" : ""
        if r.charges.total != 0 { shipping += " + \(dollars(r.charges.total, r.currency)) shipping charges" }
        if !r.isEstimate { return shipping.isEmpty ? "\(share) of sales" : "\(share) of sales, with\(shipping.dropFirst(2))" }
        // Usually one rate, but a show can run into or out of a promotion.
        let times = r.sold.map(\.created_at)
        let rates = Set(times.map { r.commission.rate(at: $0) }).sorted(by: >).map(percent)
        let names = Set(times.compactMap { r.commission.promotion(at: $0)?.name }).sorted()
        let promo = names.isEmpty ? "" : " (\(names.joined(separator: ", ")))"
        return "\(rates.joined(separator: " and ")) commission\(promo) + processing\(shipping)"
    }

    private var afterNote: String {
        let r = report
        if r.isEstimate { return "Whatnot is still working out this show" }
        if r.charges.total == 0 { return "From Whatnot" }
        return "Whatnot's \(dollars(r.earnings, r.currency)) minus \(dollars(r.charges.total, r.currency)) shipping charges"
    }

    private var leftOut: String {
        let r = report
        var notes: [String] = []
        if !r.failed.isEmpty { notes.append("Not counted: \(plural(r.failed.count, "failed or cancelled order"))") }
        if !r.waiting.isEmpty { notes.append("Waiting for payment: \(plural(r.waiting.count, "order"))") }
        if r.isEstimate && r.shippingCosts == nil && m.activity == nil && !r.giveaways.isEmpty {
            notes.append("Giveaway shipping isn't included: your token can't read shipments")
        }
        if !r.charges.expected.isEmpty {
            let cost = dollars(r.charges.expected.reduce(0) { $0 + $1.amount }, r.currency)
            notes.append("Expecting \(cost) for \(plural(r.charges.expected.count, "signature")), not in Whatnot's report yet")
        }
        if let why = r.charges.problem { notes.append("Couldn't check Whatnot's shipping charges: \(why)") }
        if r.isEstimate, !r.commission.fixed, let show = m.show, m.rateMayHaveChanged(show), m.activity == nil {
            notes.append("Your commission rate may have changed since your last finished show")
        }
        if r.mismatch { notes.append("The items listed add up to \(dollars(r.orderTotal, r.currency)); the totals are Whatnot's own") }
        return notes.joined(separator: "  •  ")
    }
}
