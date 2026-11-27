import CoreGraphics
// wins <pid>: on-screen app windows (layer -1 or 0, >400 wide) owned by pid, largest first: <window id> <w>x<h>
let pid = Int(CommandLine.arguments.dropFirst().first ?? "0") ?? 0
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
var out: [(Int, Double, Double)] = []
for w in l where (w["kCGWindowOwnerPID"] as? Int) == pid && [-1, 0].contains((w["kCGWindowLayer"] as? Int) ?? 99) {
    let b = w["kCGWindowBounds"] as? [String: Any] ?? [:]
    let width = (b["Width"] as? Double) ?? 0, height = (b["Height"] as? Double) ?? 0
    guard width > 400, height > 300 else { continue }
    out.append(((w["kCGWindowNumber"] as? Int) ?? 0, width, height))
}
for (id, w, h) in out.sorted(by: { $0.1 * $0.2 > $1.1 * $1.2 }) { print(id, "\(Int(w))x\(Int(h))") }
