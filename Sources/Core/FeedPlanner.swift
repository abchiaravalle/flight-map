import Foundation

/// Decides what to ask for next so the visible map stays fresh while staying inside each free network's rules:
/// - adsb.fi: 1 request/second per device (main source; error replies count against you, so back off on errors)
/// - adsb.lol: 500 requests/day per device without a key (backup only)
/// - OpenSky: about 400 credits/day anonymous; a box query costs 1-4 credits by area (backup + very wide views)
/// Pure logic (no networking) so it is unit-tested.
public struct FeedPlanner: Sendable {

    public enum Request: Equatable, Sendable {
        case cell(CoverageCell, FeedSource)   // adsbfi or adsblol
        case box(GeoBox)                      // OpenSky
    }

    public struct Backoff: Sendable, Equatable {
        public var until: Date = .distantPast
        public var failures = 0
    }

    public static let adsbfiSpacing: TimeInterval = 1.1
    public static let adsblolDailyBudget = 450          // of 500, leave room for searches
    public static let adsblolSpacing: TimeInterval = 4
    public static let openSkySpacing: TimeInterval = 10
    public static let openSkyWideSpacing: TimeInterval = 30
    public static let openSkyReserve = 30               // keep credits for flight tracks

    public var lastFetched: [String: Date] = [:]
    public var backoff: [FeedSource: Backoff] = [:]
    public var lastRequest: [FeedSource: Date] = [:]
    public var lolDay: String = ""
    public var lolCount = 0
    public var openSkyCredits: Int? = nil               // from X-Rate-Limit-Remaining
    public var lastWideOpenSky: Date = .distantPast

    public init() {}

    public static func dayKey(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let x = c.dateComponents([.year, .month, .day], from: d)
        return "\(x.year!)-\(x.month!)-\(x.day!)"
    }

    public func available(_ f: FeedSource, now: Date) -> Bool {
        guard (backoff[f]?.until ?? .distantPast) <= now else { return false }
        let last = lastRequest[f] ?? .distantPast
        switch f {
        case .adsbfi: return now.timeIntervalSince(last) >= Self.adsbfiSpacing
        case .adsblol:
            let used = lolDay == Self.dayKey(now) ? lolCount : 0
            return used < Self.adsblolDailyBudget && now.timeIntervalSince(last) >= Self.adsblolSpacing
        case .opensky:
            return (openSkyCredits ?? 400) > Self.openSkyReserve && now.timeIntervalSince(last) >= Self.openSkySpacing
        case .sample: return false
        }
    }

    /// Minimum age before a cell is asked again. One small cell refreshes every ~2.5 s; with several cells the
    /// round-robin itself spaces them out.
    static func minAge(cellCount: Int) -> TimeInterval { cellCount <= 1 ? 2.4 : 2.0 }

    /// The next request, or nil when everything visible is fresh enough (or every feed is resting).
    public func next(cells: [CoverageCell], complete: Bool, box: GeoBox, now: Date) -> Request? {
        // Very wide view: the readsb circles can't cover it, so fill it from OpenSky every 30 s.
        if !complete, available(.opensky, now: now), now.timeIntervalSince(lastWideOpenSky) >= Self.openSkyWideSpacing,
           (openSkyCredits ?? 400) > Self.openSkyReserve + 4 {
            return .box(box)
        }
        let minAge = Self.minAge(cellCount: cells.count)
        // Oldest visible cell first; ties broken by order (nearest the middle).
        var best: (CoverageCell, Date)?
        for c in cells {
            let t = lastFetched[c.key] ?? .distantPast
            if now.timeIntervalSince(t) < minAge { continue }
            if best == nil || t < best!.1 { best = (c, t) }
        }
        guard let (cell, _) = best else { return nil }
        if available(.adsbfi, now: now) { return .cell(cell, .adsbfi) }
        // adsb.fi resting (rate limited or down): only then spend the small backup budgets.
        if (backoff[.adsbfi]?.until ?? .distantPast) > now {
            if available(.adsblol, now: now) { return .cell(cell, .adsblol) }
            if available(.opensky, now: now) { return .box(Self.box(around: cell)) }
        }
        return nil
    }

    public static func box(around c: CoverageCell) -> GeoBox {
        let dLat = c.radiusNM / 60
        let dLon = c.radiusNM / max(1, 60 * cos(c.center.lat * .pi / 180))
        return GeoBox(south: c.center.lat - dLat, west: c.center.lon - dLon, north: c.center.lat + dLat, east: c.center.lon + dLon)
    }

    // MARK: bookkeeping

    public mutating func willSend(_ r: Request, now: Date) {
        switch r {
        case .cell(let c, let f):
            lastRequest[f] = now
            lastFetched[c.key] = now
            if f == .adsblol {
                let k = Self.dayKey(now)
                if lolDay != k { lolDay = k; lolCount = 0 }
                lolCount += 1
            }
        case .box:
            lastRequest[.opensky] = now
        }
    }

    /// Record a wide (whole-view) OpenSky fill.
    public mutating func markWide(now: Date) { lastWideOpenSky = now }

    public mutating func succeeded(_ f: FeedSource) { backoff[f] = Backoff() }

    /// Error replies: honour Retry-After, else back off 5 s, 10 s, 20 s ... up to 5 minutes.
    public mutating func failed(_ f: FeedSource, status: Int?, retryAfter: TimeInterval?, now: Date) {
        var b = backoff[f] ?? Backoff()
        b.failures += 1
        let exp = min(300, 5 * pow(2, Double(b.failures - 1)))
        var wait = retryAfter.map { max($0, 2) } ?? exp
        if status == 403 { wait = max(wait, 600) }   // blocked: don't keep knocking
        if f == .opensky, status == 429 { wait = max(wait, 3600) }
        b.until = now.addingTimeInterval(min(wait, 3600 * 6))
        backoff[f] = b
    }

    /// Forget cells nobody has looked at for a while (keeps the dictionary small).
    public mutating func prune(now: Date) {
        lastFetched = lastFetched.filter { now.timeIntervalSince($0.value) < 600 }
    }

    /// OpenSky's price for a box query (anonymous users): <=25 sq deg 1, <=100 2, <=400 3, more 4.
    public static func openSkyCost(_ box: GeoBox) -> Int {
        let a = box.areaSqDeg
        if a <= 25 { return 1 }
        if a <= 100 { return 2 }
        if a <= 400 { return 3 }
        return 4
    }
}
