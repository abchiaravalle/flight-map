#if os(macOS) && DEBUG
import SwiftUI
import AppKit

/// Test-only Mac harness (Debug builds, `-fmHarness YES`): no Dock icon, never takes focus, window kept at the
/// bottom of the stack so whoever is using the Mac isn't disturbed; tools/mac_capture.sh grabs ONLY this window.
enum MacTestHarness {
    static var window: NSWindow?
    /// The harness window sits behind everything, so macOS App Nap would freeze its timers; opt out while testing.
    static var activity: NSObjectProtocol?

    @MainActor static func startIfAsked(model: AppModel) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "fmHarness") else { return }
        NSApp.setActivationPolicy(.accessory)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled],
                                                         reason: "UI test capture")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.0))
            let w = d.double(forKey: "fmWinW") > 0 ? d.double(forKey: "fmWinW") : 1360
            let h = d.double(forKey: "fmWinH") > 0 ? d.double(forKey: "fmWinH") : 860
            for other in NSApp.windows where other.isVisible { other.close() }
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
            win.title = "Flight Map"
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: RootView().environment(model))
            host.sizingOptions = []
            win.contentView = host
            win.setFrameOrigin(NSPoint(x: 40, y: 40))
            win.level = .normal
            win.orderBack(nil)
            window = win
        }
    }
}
#endif
