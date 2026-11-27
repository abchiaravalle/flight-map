import Foundation

/// Decides what to ask for next so the visible map stays fresh while staying inside each free network's rules:
/// - adsb.fi: 1 request/second per device (main source; error replies count against you, so back off on errors).
///   Personal, non-commercial use, credit adsb.fi with a link.
/// - adsb.lol: 500 requests/day per device without a key (ODbL). Backup when adsb.fi is resting, and flight paths.
/// Pure logic (no networking) so it is unit-tested.
public struct FeedPlanner: Sendable {

    public enum Request: Equatable, Sendable {
        case cell(CoverageCell, FeedSource)   // adsbfi or adsblol
    }

    public struct Backoff: Sendable, Equatable {
        public var until: Date = .distantPast
        public var failures = 0
    }

    public static let adsbfiSpacing: TimeInterval = 1.1
    /// Of adsb.lol's 500/day: map backup may use this many, the rest is kept for flight paths and searches.
    public static let adsblolDailyBudget = 380
    public static let adsblolDailyCap = 480
    public static let adsblolSpacing: TimeInterval = 5
    /// Filling a freshly opened wide view: adsb.lol helps (one every 1.2 s, at most 12 per fill) so the screen
    /// fills about twice as fast. Costs at most 12 of its 500 daily requests per fill.
    public static let burstSpacing: TimeInterval = 1.2
    public static let burstMax = 12
    public var burstUsed = 0

    public var lastFetched: [String: Date] = [:]
    public var backoff: [FeedSource: Backoff] = [:]
    public var lastRequest: [FeedSource: Date] = [:]
    public var lolDay: String = ""
    public var lolCount = 0
    /// adsb.lol's own count from X-RateLimit-Remaining, when it told us.
    public var lolRemaining: Int? = nil

    public init() {}

    public static func dayKey(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let x = c.dateComponents([.year, .month, .day], from: d)
        return "\(x.year!)-\(x.month!)-\(x.day!)"
    }

    func lolUsed(_ now: Date) -> Int { lolDay == Self.dayKey(now) ? lolCount : 0 }

    public func available(_ f: FeedSource, now: Date) -> Bool {
        guard (backoff[f]?.until ?? .distantPast) <= now else { return false }
        let last = lastRequest[f] ?? .distantPast
        switch f {
        case .adsbfi: return now.timeIntervalSince(last) >= Self.adsbfiSpacing
        case .adsblol:
            if let r = lolRemaining, r <= 500 - Self.adsblolDailyBudget { return false }
            return lolUsed(now) < Self.adsblolDailyBudget && now.timeIntervalSince(last) >= Self.adsblolSpacing
        case .airframes, .sample: return false
        }
    }

    /// One-off adsb.lol calls (a flight path when a plane is tapped): allowed up to the daily cap, never the map's share.
    public func lolOneOffAllowed(now: Date) -> Bool {
        guard (backoff[.adsblol]?.until ?? .distantPast) <= now else { return false }
        if let r = lolRemaining, r <= 500 - Self.adsblolDailyCap { return false }
        return lolUsed(now) < Self.adsblolDailyCap
    }

    static func minAge(cellCount: Int) -> TimeInterval { cellCount <= 1 ? 2.4 : 2.0 }

    /// The next request, or nil when everything visible is fresh enough (or every feed is resting).
    public func next(cells: [CoverageCell], now: Date) -> Request? {
        let minAge = Self.minAge(cellCount: cells.count)
        let unfetched = cells.filter { lastFetched[$0.key] == nil }
        var best: (CoverageCell, Date)?
        for c in cells {
            let t = lastFetched[c.key] ?? .distantPast
            if now.timeIntervalSince(t) < minAge { continue }
            if best == nil || t < best!.1 { best = (c, t) }
        }
        guard let (cell, _) = best else { return nil }
        if available(.adsbfi, now: now) { return .cell(cell, .adsbfi) }
        // adsb.fi resting (rate limited or down): only then spend the small backup budget.
        if (backoff[.adsbfi]?.until ?? .distantPast) > now, available(.adsblol, now: now) { return .cell(cell, .adsblol) }
        // Big empty view: let adsb.lol fill the far side while adsb.fi works from the middle out.
        if unfetched.count >= 4, burstUsed < Self.burstMax, burstAvailable(now: now), let far = unfetched.last {
            return .cell(far, .adsblol)
        }
        return nil
    }

    func burstAvailable(now: Date) -> Bool {
        guard (backoff[.adsblol]?.until ?? .distantPast) <= now else { return false }
        if let r = lolRemaining, r <= 500 - Self.adsblolDailyBudget { return false }
        return lolUsed(now) < Self.adsblolDailyBudget && now.timeIntervalSince(lastRequest[.adsblol] ?? .distantPast) >= Self.burstSpacing
    }

    /// Call when the view is fully loaded so the next big jump gets a fresh burst.
    public mutating func resetBurstIfFilled(cells: [CoverageCell]) {
        if cells.allSatisfy({ lastFetched[$0.key] != nil }) { burstUsed = 0 }
    }

    // MARK: bookkeeping

    public mutating func willSend(_ r: Request, now: Date) {
        switch r {
        case .cell(let c, let f):
            lastRequest[f] = now
            lastFetched[c.key] = now
            if f == .adsblol {
                countLol(now)
                if (backoff[.adsbfi]?.until ?? .distantPast) <= now { burstUsed += 1 }
            }
        }
    }

    public mutating func countLol(_ now: Date) {
        let k = Self.dayKey(now)
        if lolDay != k { lolDay = k; lolCount = 0; lolRemaining = nil }
        lolCount += 1
    }

    public mutating func succeeded(_ f: FeedSource) { backoff[f] = Backoff() }

    /// Error replies: honour Retry-After, else back off 5 s, 10 s, 20 s ... up to 5 minutes.
    public mutating func failed(_ f: FeedSource, status: Int?, retryAfter: TimeInterval?, now: Date) {
        var b = backoff[f] ?? Backoff()
        b.failures += 1
        let exp = min(300, 5 * pow(2, Double(b.failures - 1)))
        var wait = retryAfter.map { max($0, 2) } ?? exp
        if status == 403 { wait = max(wait, 600) }   // refused: don't keep knocking
        b.until = now.addingTimeInterval(min(wait, 3600 * 6))
        backoff[f] = b
    }

    /// Forget cells nobody has looked at for a while (keeps the dictionary small).
    public mutating func prune(now: Date) {
        lastFetched = lastFetched.filter { now.timeIntervalSince($0.value) < 600 }
    }
}
