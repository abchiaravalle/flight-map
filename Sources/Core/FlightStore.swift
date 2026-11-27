import Foundation

/// The live set of aircraft. Pure value logic (merging, pruning, filtering) so it is unit-tested.
public struct FlightStore: Sendable {
    public private(set) var aircraft: [String: Aircraft] = [:]
    /// When each plane was last seen in ANY reply (local clock).
    public private(set) var lastSeen: [String: Date] = [:]

    /// A plane whose newest position is older than this is removed.
    public static let maxPositionAge: TimeInterval = 70
    /// A plane missing from a fresh reply for a circle it should be in is removed after this long.
    public static let missingGrace: TimeInterval = 20

    public init() {}

    public var count: Int { aircraft.count }

    public struct MergeResult: Sendable, Equatable {
        public var added = 0
        public var updated = 0
        public var removed = 0
        /// Planes whose shown position may jump: the caller turns these into glide corrections.
        public var moved: [String] = []
    }

    /// Fold one reply in. `coverage` is the area the reply fully covers (circle or box); planes we hold inside it
    /// that the reply didn't mention, and that haven't been heard for `missingGrace`, are dropped.
    @discardableResult
    public mutating func merge(_ batch: [Aircraft], coverage: Coverage?, now: Date) -> MergeResult {
        var r = MergeResult()
        var inBatch = Set<String>()
        for a in batch {
            inBatch.insert(a.hex)
            lastSeen[a.hex] = now
            if let old = aircraft[a.hex] {
                // Only take it if it is at least as fresh (overlapping circles return the same plane twice).
                guard a.positionTime >= old.positionTime.addingTimeInterval(-0.5) else {
                    aircraft[a.hex] = old.merged(with: old)   // keep, but remember we saw it
                    continue
                }
                let merged = old.merged(with: a)
                if merged.lat != old.lat || merged.lon != old.lon { r.moved.append(a.hex) }
                aircraft[a.hex] = merged
                r.updated += 1
            } else {
                aircraft[a.hex] = a
                r.added += 1
            }
        }
        if let coverage {
            for (hex, a) in aircraft where !inBatch.contains(hex) && coverage.contains(Geo.Point(lat: a.lat, lon: a.lon)) {
                if now.timeIntervalSince(lastSeen[hex] ?? .distantPast) > Self.missingGrace {
                    aircraft[hex] = nil; lastSeen[hex] = nil; r.removed += 1
                }
            }
        }
        r.removed += prune(now: now)
        return r
    }

    /// Drop planes with old positions. Returns how many went.
    @discardableResult
    public mutating func prune(now: Date) -> Int {
        let stale = aircraft.filter { now.timeIntervalSince($0.value.positionTime) > Self.maxPositionAge }.map(\.key)
        for h in stale { aircraft[h] = nil; lastSeen[h] = nil }
        return stale.count
    }

    /// Drop planes far outside what anyone is looking at (keeps memory flat while panning the globe).
    public mutating func keepOnly(near box: GeoBox, now: Date, pinned: String?) {
        let big = box.padded(1.0)
        for (hex, a) in aircraft where hex != pinned && !big.contains(Geo.Point(lat: a.lat, lon: a.lon)) {
            if now.timeIntervalSince(lastSeen[hex] ?? .distantPast) > 30 { aircraft[hex] = nil; lastSeen[hex] = nil }
        }
    }

    public mutating func removeAll() { aircraft = [:]; lastSeen = [:] }

    public enum Coverage: Sendable {
        case circle(CoverageCell)
        case box(GeoBox)
        func contains(_ p: Geo.Point) -> Bool {
            switch self {
            case .circle(let c): return Geo.distanceNM(c.center, p) <= c.radiusNM * 0.97
            case .box(let b): return b.contains(p)
            }
        }
    }
}

/// What the user chose to hide. Applied when drawing and counting.
public struct FlightFilter: Codable, Equatable, Sendable {
    public var showGround = true
    public var showGliders = true          // gliders, balloons, drones, ultralights
    public var showHelicopters = true
    public var militaryOnly = false
    public var minAltitudeFt = 0
    public var maxAltitudeFt = 60000
    public var airlineICAO: String? = nil  // "DAL" = Delta only

    public init() {}

    public static let altitudeCeiling = 60000

    public var isActive: Bool {
        !showGround || !showGliders || !showHelicopters || militaryOnly || minAltitudeFt > 0
            || maxAltitudeFt < Self.altitudeCeiling || airlineICAO != nil
    }

    public func allows(_ a: Aircraft) -> Bool {
        if a.emergencyKind != nil && airlineICAO == nil && !militaryOnly { return true }   // never hide an emergency
        if militaryOnly && !a.military { return false }
        if let al = airlineICAO, !(a.callsign ?? "").hasPrefix(al) { return false }
        let k = a.kind
        if a.onGround || k == .ground { if !showGround { return false } }
        if !showGliders && [.glider, .balloon, .drone].contains(k) { return false }
        if !showHelicopters && k == .helicopter { return false }
        if !a.onGround, let alt = a.altitudeFt {
            if alt < minAltitudeFt { return false }
            if maxAltitudeFt < Self.altitudeCeiling && alt > maxAltitudeFt { return false }
        }
        return true
    }
}

/// Altitude -> color. Ground is slate; low is coral, then amber, lime, teal, sky blue, and violet at the top,
/// so climbing and descending traffic reads at a glance. Returned as plain RGB so Core stays UI-free.
public enum AltitudePalette {
    public struct RGB: Equatable, Sendable { public var r, g, b: Double }
    static let stops: [(Double, RGB)] = [
        (0, RGB(r: 1.00, g: 0.42, b: 0.36)),
        (2000, RGB(r: 1.00, g: 0.58, b: 0.24)),
        (6000, RGB(r: 1.00, g: 0.80, b: 0.20)),
        (10000, RGB(r: 0.62, g: 0.90, b: 0.30)),
        (18000, RGB(r: 0.20, g: 0.86, b: 0.70)),
        (28000, RGB(r: 0.26, g: 0.70, b: 1.00)),
        (36000, RGB(r: 0.48, g: 0.52, b: 1.00)),
        (45000, RGB(r: 0.78, g: 0.44, b: 1.00)),
    ]
    public static let ground = RGB(r: 0.62, g: 0.66, b: 0.72)
    public static let bands = 24

    public static func color(altitudeFt: Int?, onGround: Bool) -> RGB {
        guard !onGround, let alt = altitudeFt else { return onGround ? ground : RGB(r: 0.85, g: 0.85, b: 0.88) }
        let a = Double(max(0, alt))
        if a <= stops[0].0 { return stops[0].1 }
        for i in 1..<stops.count where a <= stops[i].0 {
            let (a0, c0) = stops[i - 1], (a1, c1) = stops[i]
            let t = (a - a0) / (a1 - a0)
            return RGB(r: c0.r + (c1.r - c0.r) * t, g: c0.g + (c1.g - c0.g) * t, b: c0.b + (c1.b - c0.b) * t)
        }
        return stops.last!.1
    }

    /// Quantized band (0 = ground/unknown, 1...bands) so plane images can be cached per band.
    public static func band(altitudeFt: Int?, onGround: Bool) -> Int {
        guard !onGround, let alt = altitudeFt else { return 0 }
        let a = min(45000, max(0, alt))
        return 1 + min(bands - 1, Int(Double(a) / 45000 * Double(bands)))
    }

    public static func bandColor(_ band: Int) -> RGB {
        if band == 0 { return ground }
        let alt = Int((Double(band - 1) + 0.5) / Double(bands) * 45000)
        return color(altitudeFt: alt, onGround: false)
    }
}
