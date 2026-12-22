import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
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
            CommandGroup(after: .newItem) {
                Button("Export Spreadsheet…") { model.export() }
                    .keyboardShortcut("e")
                    .disabled(model.report == nil || model.activity != nil)
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(!model.connected)
            }
        }

        Settings { SettingsView().environmentObject(model) }
    }
}
