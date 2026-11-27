import SwiftUI

@main
struct FlightMapApp: App {
    @State private var model = AppModel.shared
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    #endif

    #if os(macOS)
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("Search") { model.showingSearch = true }.keyboardShortcut("f")
                Button("Filters…") { model.showingFilters = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Planes Near Me") { model.showingOverhead = true }.keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Toggle("Weather Radar", isOn: Binding(get: { model.settings.showRadar }, set: { model.settings.showRadar = $0 }))
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
        Settings { SettingsView().environment(model) }
    }
    #else
    var body: some Scene {
        WindowGroup {
            RootView().environment(model)
        }
    }
    #endif
}

#if os(macOS)
import AppKit
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEBUG
        MacTestHarness.startIfAsked(model: AppModel.shared)
        #endif
    }
}
#endif
