import Foundation
import UserNotifications

/// Saved planes live in this device's own storage (UserDefaults). Nothing is uploaded anywhere.
enum SavedStore {
    static let key = "saved.v1", watchKey = "savedWatch.v1"
    nonisolated(unsafe) static var disabled = false

    static func load() -> [SavedPlane] {
        guard let d = UserDefaults.standard.data(forKey: key), let l = try? JSONDecoder().decode([SavedPlane].self, from: d) else { return [] }
        return l
    }
    static func save(_ l: [SavedPlane]) {
        guard !disabled, let d = try? JSONEncoder().encode(l) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }
    static func loadWatch() -> [String: WatchEvents.State] {
        guard let d = UserDefaults.standard.data(forKey: watchKey),
              let m = try? JSONDecoder().decode([String: WatchEvents.State].self, from: d) else { return [:] }
        return m
    }
    static func saveWatch(_ m: [String: WatchEvents.State]) {
        guard !disabled, let d = try? JSONEncoder().encode(m) else { return }
        UserDefaults.standard.set(d, forKey: watchKey)
    }
}

/// Local notifications only (no push server): the app checks saved planes while it's open, and iOS lets it check
/// again now and then in the background.
enum Notifier {
    static func askOnce() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(event e: WatchEvents.Event, plane p: SavedPlane, catalog: Catalog) {
        let c = UNMutableNotificationContent()
        let name = p.note.isEmpty ? p.registration : "\(p.registration) · \(p.note)"
        let cs = p.lastCallsign.map { " as \($0)" } ?? ""
        switch e.kind {
        case .tookOff: c.title = "\(name) is flying"; c.body = "Took off\(cs). Tap to watch it."
        case .landed: c.title = "\(name) landed"; c.body = "On the ground\(cs)."
        }
        c.sound = .default
        c.userInfo = ["registration": p.registration]
        let r = UNNotificationRequest(identifier: "\(p.registration)-\(e.kind.rawValue)-\(Int(Date().timeIntervalSince1970 / 300))", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r)
    }
}
