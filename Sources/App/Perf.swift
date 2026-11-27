import Foundation
import QuartzCore

/// Test-only speed meter (-fmLog YES): frame cost, dropped frames, screen rebuilds, data work. Prints every 2 s.
@MainActor final class Perf {
    static let shared = Perf()
    var enabled = UserDefaults.standard.bool(forKey: "fmLog")
    private var renderMs: [Double] = []
    private var lastFrame: CFTimeInterval = 0
    private var dropped = 0
    private var frames = 0
    var bodies = 0
    var mapUpdates = 0
    var slowUpdates = 0
    var slowUpdateMs = 0.0
    var applyMs = 0.0
    var decodeMs = 0.0
    var onScreen = 0
    var panShifts = 0
    var interval = 0.0
    private var busyMs = 0.0
    private var windowStart = CACurrentMediaTime()
    private var last = CACurrentMediaTime()

    /// `mapMoving`: only frames during a pan/zoom count toward "dropped" (when nothing moves, the app skips
    /// frames on purpose to save battery).
    func frame(costMs: Double, mapMoving: Bool = false) {
        guard enabled else { return }
        let now = CACurrentMediaTime()
        if mapMoving, lastFrame > 0, now - lastFrame > 0.034, now - lastFrame < 0.5 { dropped += 1 }
        lastFrame = now
        frames += 1
        busyMs += costMs
        renderMs.append(costMs)
        flushIfDue(now)
    }

    func flushIfDue(_ now: CFTimeInterval = CACurrentMediaTime()) {
        guard enabled, now - last >= 2 else { return }
        let s = renderMs.sorted()
        let avg = s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count)
        let p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        let busy = busyMs / max(1, (now - windowStart) * 1000) * 100
        print(String(format: "FMPERF busy=%.1f%% frames=%d droppedWhileMoving=%d render_avg=%.2fms p95=%.2fms max=%.2fms onscreen=%d panShifts=%d bodies=%d mapUpdates=%d slow=%d/%.1fms apply=%.1fms decode=%.1fms",
                     busy, frames, dropped, avg, p95, s.last ?? 0, onScreen, panShifts, bodies, mapUpdates, slowUpdates, slowUpdateMs, applyMs, decodeMs))
        renderMs.removeAll(keepingCapacity: true)
        frames = 0; dropped = 0; panShifts = 0; busyMs = 0; windowStart = now; bodies = 0; mapUpdates = 0; slowUpdates = 0; slowUpdateMs = 0; applyMs = 0; decodeMs = 0
        last = now
    }
}
