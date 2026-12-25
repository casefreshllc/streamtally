import StreamTallyCore
import SwiftUI

/// Connects StreamTally to the seller's Whatnot account with a personal access token.
struct ConnectView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var problem = ""
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect your Whatnot account").font(.title2.bold())
            Text("In Whatnot's developer dashboard, create a personal access token with **read** access to "
                 + "**orders**, **shows** and **shipments**, and **write** access to **reports**, then paste it here. "
                 + "Whatnot needs “write” to make the report that lists your shipping charges; StreamTally never changes anything.")
                .fixedSize(horizontal: false, vertical: true)
            Link("Open the developer dashboard", destination: WhatnotAPI.tokenPage)
            SecureField("Personal access token", text: $token)
                .textFieldStyle(.roundedBorder)
                .onSubmit(connect)
            Text("Your token is kept in your Mac's Keychain.").font(.callout).foregroundStyle(.secondary)
            if !problem.isEmpty {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if checking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect", action: connect).keyboardShortcut(.defaultAction)
                    .disabled(checking || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 500)
    }

    private func connect() {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !checking else { return }
        checking = true
        problem = ""
        Task {
            do {
                _ = try await WhatnotAPI(token: t).check()
                try m.connect(token: t)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            checking = false
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Form {
            Section("Fee estimate") {
                Picker("Commission", selection: $m.customCommission) {
                    Text("Automatic (\(automatic))").tag(false)
                    Text("Custom").tag(true)
                }
                if m.customCommission {
                    TextField("Commission %", value: $m.commissionPercent, format: .number.precision(.fractionLength(0...2)))
                }
                Text("Only used until Whatnot finishes a show's numbers. Automatic uses the rate Whatnot charged on "
                     + "your latest finished show. Payment processing (2.9% + 30¢ per order) is added to it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Whatnot account") {
                if m.connected {
                    Button("Change Token…") { m.connecting = true }
                    Button("Disconnect", role: .destructive) { m.disconnect() }
                } else {
                    Button("Connect…") { m.connecting = true }
                }
            }
            Section {
                Toggle("Answer requests left in the Requests folder", isOn: $m.answerRequests)
            } header: {
                Text("Requests")
            } footer: {
                Text("While StreamTally is open, a file like {\"show\": \"2026-12-21\"} left in Documents/StreamTally Exports/Requests gets that show's spreadsheet saved and an answer written next to it. This is how Claude asks for a show's sales.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            UpdateSettings()
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 600)
        .onChange(of: m.customCommission) { m.commissionChanged() }
        .onChange(of: m.commissionPercent) { m.commissionChanged() }
    }

    private var automatic: String {
        let rate = Decimal(string: m.learnedCommission, locale: Locale(identifier: "en_US_POSIX")) ?? Fees.standardCommission
        return rate.formatted(.percent.precision(.fractionLength(0...2)))
    }
}
