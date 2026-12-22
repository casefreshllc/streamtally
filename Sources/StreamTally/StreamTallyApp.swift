import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Not with made-up data, unless the build points it at a test update for its screenshot.
        let env = ProcessInfo.processInfo.environment
        if env["STREAMTALLY_DEMO"] == nil || !(env["STREAMTALLY_UPDATE_URL"] ?? "").isEmpty { UpdateController.shared.start() }
    }
}

/// Starts the window, or with --export / --list-shows runs from Terminal without it.
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if Command.isRequested(args) { exit(Command.run(args)) }
        StreamTallyApp.main()
    }
}

struct StreamTallyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("StreamTally", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 520)
        }
        .defaultSize(width: 1080, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { UpdateController.shared.checkFromMenu() }
            }
            CommandGroup(after: .newItem) {
                Button("Export Spreadsheet…") { model.export() }
                    .keyboardShortcut("e")
                    .disabled(model.report == nil || model.activity != nil)
                Button("Save to Exports Folder") { model.saveToFolder() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.report == nil || model.activity != nil)
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(!model.connected)
            }
        }

        Settings { SettingsView().environmentObject(model) }
    }
}
