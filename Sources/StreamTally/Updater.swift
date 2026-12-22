// 1-click updates, the same way Robobuddy and HammerSlip do them.
//
// Every release on GitHub has a small latest.json next to the .dmg:
//     {"version": "1.1.1", "notes_url": "...", "mac": {"url": ".../StreamTally-1.1.1.dmg", "sha256": "…"}}
// StreamTally reads it, and if the version is newer, downloads the .dmg, checks its SHA-256
// fingerprint (so a damaged or tampered download is never installed), and a small helper
// waits for StreamTally to quit, copies the new app over this one and opens it.

import AppKit
import CryptoKit
import SwiftUI

enum AppInfo {
    static let updatesRepo = "casefreshllc/streamtally"
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Updater {
    struct Info {
        let version: String
        let url: String?
        let sha256: String?
        let notesURL: String?
    }

    static var latestURL: URL {
        if let test = ProcessInfo.processInfo.environment["STREAMTALLY_UPDATE_URL"],
           !test.isEmpty, let url = URL(string: test) { return url }
        return URL(string: "https://github.com/\(AppInfo.updatesRepo)/releases/latest/download/latest.json")!
    }

    static func versionTuple(_ v: String) -> [Int] {
        var out = v.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" })
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { Int(String($0.filter(\.isNumber))) ?? 0 }
        while out.count < 3 { out.append(0) }
        return out
    }

    static func isNewer(_ latest: String, than current: String = AppInfo.version) -> Bool {
        versionTuple(current).lexicographicallyPrecedes(versionTuple(latest))
    }

    private static func request(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.setValue("StreamTally/\(AppInfo.version) (Mac)", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// The latest release's details.
    static func check() async throws -> Info {
        let data: Data
        do {
            let (d, r) = try await URLSession.shared.data(for: request(latestURL, timeout: 10))
            if let h = r as? HTTPURLResponse, h.statusCode != 200 { throw AppError("HTTP \(h.statusCode)") }
            data = d
        } catch {
            throw AppError("Couldn't reach the update server (\(error.localizedDescription)).")
        }
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let v = j["version"] else { throw AppError("The update information was unreadable.") }
        let mac = j["mac"] as? [String: Any]
        return Info(version: "\(v)", url: mac?["url"] as? String, sha256: mac?["sha256"] as? String,
                    notesURL: j["notes_url"] as? String)
    }

    static func sha256(of url: URL) throws -> String {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// Download the .dmg, check its fingerprint, and return where it is.
    static func download(_ info: Info) async throws -> URL {
        guard let s = info.url, let url = URL(string: s), let want = info.sha256?.lowercased(), want.count == 64 else {
            throw AppError("The update is missing its download details.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("streamtally_update_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(url.lastPathComponent.isEmpty ? "update.dmg" : url.lastPathComponent)
        do {
            let (tmp, r) = try await URLSession.shared.download(for: request(url, timeout: 120))
            if let h = r as? HTTPURLResponse, h.statusCode != 200 { throw AppError("HTTP \(h.statusCode)") }
            try FileManager.default.moveItem(at: tmp, to: dest)
        } catch {
            throw AppError("The download failed (\(error.localizedDescription)).")
        }
        if try sha256(of: dest) != want {
            try? FileManager.default.removeItem(at: dest)
            throw AppError("The download didn't match its fingerprint, so it wasn't installed. Please try again.")
        }
        return dest
    }

    /// Replaces the app with the new version once it has quit, then opens it.
    static let macScript = #"""
    #!/bin/bash
    # Replaces the app with the new version once it has quit, then opens it.
    PID="$1"; APP="$2"; DMG="$3"
    for i in $(seq 1 60); do kill -0 "$PID" 2>/dev/null || break; sleep 0.5; done
    # Still open after 30 seconds: close it, so the new version doesn't open next to the old one.
    if kill -0 "$PID" 2>/dev/null; then
      kill "$PID" 2>/dev/null
      for i in $(seq 1 20); do kill -0 "$PID" 2>/dev/null || break; sleep 0.5; done
      kill -9 "$PID" 2>/dev/null
      sleep 1
    fi
    MNT="$(mktemp -d /tmp/streamtally_mnt.XXXXXX)"
    if ! hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null; then
      open "$DMG"; exit 1
    fi
    NEW="$(ls -d "$MNT"/*.app 2>/dev/null | head -1)"
    if [ -z "$NEW" ]; then hdiutil detach "$MNT" -quiet; open "$DMG"; exit 1; fi
    # The new version is installed under its own name, next to where the old one was.
    DEST="$(dirname "$APP")/$(basename "$NEW")"
    rm -rf "$APP.updating-old"
    if mv "$APP" "$APP.updating-old" && rm -rf "$DEST" && ditto "$NEW" "$DEST"; then
      rm -rf "$APP.updating-old"
    else
      rm -rf "$DEST"; mv "$APP.updating-old" "$APP" 2>/dev/null
      hdiutil detach "$MNT" -quiet; open "$DMG"; exit 1
    fi
    hdiutil detach "$MNT" -quiet
    rm -f "$DMG"
    open "$DEST"
    """#

    /// Start installing the downloaded .dmg. StreamTally must quit right after this returns
    /// (the helper waits for it). Returns false when it opened the .dmg for a manual install.
    @discardableResult
    static func install(dmg: URL) throws -> Bool {
        let app = Bundle.main.bundleURL
        let parent = app.deletingLastPathComponent()
        if app.pathExtension != "app" || !FileManager.default.isWritableFile(atPath: parent.path) {
            // Can't replace it ourselves (e.g. running from the .dmg): open the new .dmg so
            // it can be dragged into Applications by hand.
            NSWorkspace.shared.open(dmg)
            return false
        }
        let script = dmg.deletingLastPathComponent().appendingPathComponent("install_update.sh")
        try Data(macScript.utf8).write(to: script)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "nohup /bin/bash \"$0\" \"$1\" \"$2\" \"$3\" >/dev/null 2>&1 &",
                       script.path, "\(ProcessInfo.processInfo.processIdentifier)", app.path, dmg.path]
        try p.run()
        p.waitUntilExit()
        return true
    }
}

/// What the window, the menu and Settings show about updates. Runs on the main thread.
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    @Published private(set) var available: Updater.Info?
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var lastResult = ""

    @Published var autoCheck: Bool {
        didSet { UserDefaults.standard.set(autoCheck, forKey: "updates.autoCheck") }
    }

    private var timer: Timer?
    private var started = false

    private init() {
        autoCheck = UserDefaults.standard.object(forKey: "updates.autoCheck") as? Bool ?? true
    }

    /// Checks shortly after launch and then twice a day, while automatic checks are on.
    func start() {
        guard !started else { return }
        started = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if let self, self.autoCheck { self.check(manual: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if let self, self.autoCheck { self.check(manual: false) }
            }
        }
    }

    /// "Check for Updates…" in the StreamTally menu: says what it found in an alert,
    /// unless there's an update (then the window's banner offers it).
    func checkFromMenu() {
        tellResult = true
        check(manual: true)
    }

    private var tellResult = false

    func check(manual: Bool) {
        guard !checking, !installing else { return }
        checking = true
        if manual { lastResult = "Checking…" }
        Task {
            var info: Updater.Info?, err: String?
            do { info = try await Updater.check() } catch { err = error.localizedDescription }
            checked(info, err, manual: manual)
        }
    }

    private func checked(_ info: Updater.Info?, _ err: String?, manual: Bool) {
        checking = false
        if let info, Updater.isNewer(info.version) {
            available = info
            lastResult = "Version \(info.version) is available."
        } else if info != nil {
            available = nil
            lastResult = "You have the latest version (\(AppInfo.version))."
        } else if manual {
            lastResult = "Couldn't check for updates right now. \(err ?? "")"
        }
        if tellResult {
            tellResult = false
            if available == nil {
                let alert = NSAlert()
                alert.messageText = info == nil ? "Couldn't check for updates" : "StreamTally is up to date"
                alert.informativeText = lastResult
                alert.runModal()
            }
        }
    }

    /// The 1-click update: download, check, then quit so the helper can swap the app.
    func installNow() {
        guard let info = available, !installing else { return }
        installing = true
        lastResult = "Downloading \(info.version)…"
        Task {
            do {
                let dmg = try await Updater.download(info)
                install(dmg, info)
            } catch {
                failed(error.localizedDescription)
            }
        }
    }

    private func install(_ dmg: URL, _ info: Updater.Info) {
        lastResult = "Installing \(info.version)…"
        do {
            if try Updater.install(dmg: dmg) {
                quitForUpdate()
            } else {
                installing = false
                lastResult = "Drag the new StreamTally from the window that opened into Applications."
            }
        } catch {
            failed(error.localizedDescription)
        }
    }

    /// Quit so the update can be installed. Windows, sheets and alerts are closed first,
    /// because macOS won't quit an app while one is showing, and if anything still keeps
    /// StreamTally open it exits anyway after a few seconds, so the update never waits.
    func quitForUpdate() {
        if NSApp.modalWindow != nil { NSApp.abortModal() }
        for w in NSApp.windows where w.isVisible {
            if let sheet = w.attachedSheet { w.endSheet(sheet) }
            w.orderOut(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(0) }
    }

    private func failed(_ message: String) {
        installing = false
        lastResult = "The update didn't install."
        let alert = NSAlert()
        alert.messageText = "The update didn't install."
        alert.informativeText = message
        alert.runModal()
    }
}

/// Shown at the top of the window when a new version is out.
struct UpdateBanner: View {
    @ObservedObject var updates = UpdateController.shared

    var body: some View {
        if let info = updates.available {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("StreamTally \(info.version) is available").font(.callout.weight(.semibold))
                    Text(updates.installing ? updates.lastResult : "You have \(AppInfo.version)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let notes = info.notesURL.flatMap(URL.init(string:)) {
                    Link("What's new", destination: notes).font(.callout)
                }
                Button(updates.installing ? "Updating…" : "Update") { updates.installNow() }
                    .disabled(updates.installing)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.tint.opacity(0.12))
        }
    }
}

/// The Updates part of Settings.
struct UpdateSettings: View {
    @ObservedObject var updates = UpdateController.shared

    var body: some View {
        Section {
            HStack {
                Text("You have version \(AppInfo.version)")
                Spacer()
                if let info = updates.available {
                    Button(updates.installing ? "Updating…" : "Update to \(info.version)") { updates.installNow() }
                        .disabled(updates.installing)
                } else {
                    Button(updates.checking ? "Checking…" : "Check for Updates") { updates.check(manual: true) }
                        .disabled(updates.checking)
                }
            }
            if !updates.lastResult.isEmpty {
                Text(updates.lastResult).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Check for updates automatically", isOn: $updates.autoCheck)
        } header: {
            Text("Updates")
        } footer: {
            Text("Updating is one click: StreamTally downloads the new version, checks it, closes, replaces itself and opens again. Your token and settings are kept.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
