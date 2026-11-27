import Foundation
import CoreLocation

/// Great-circle math on a sphere (good to well under 0.5% for anything this app draws).
public enum Geo {
    public static let earthRadiusNM = 3440.065
    public static let earthRadiusKm = 6371.0088
    static let d2r = Double.pi / 180, r2d = 180 / Double.pi

    public struct Point: Equatable, Hashable, Sendable {
        public var lat: Double
        public var lon: Double
        public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
        public var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    }

    /// Distance in nautical miles.
    public static func distanceNM(_ a: Point, _ b: Point) -> Double {
        let p1 = a.lat * d2r, p2 = b.lat * d2r
        let dp = (b.lat - a.lat) * d2r, dl = (b.lon - a.lon) * d2r
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthRadiusNM * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from a to b, degrees 0..<360.
    public static func bearing(_ a: Point, _ b: Point) -> Double {
        let p1 = a.lat * d2r, p2 = b.lat * d2r, dl = (b.lon - a.lon) * d2r
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * r2d + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The point `distanceNM` away from `a` heading `bearingDeg`.
    public static func destination(_ a: Point, bearingDeg: Double, distanceNM d: Double) -> Point {
        let dr = d / earthRadiusNM, b = bearingDeg * d2r
        let p1 = a.lat * d2r, l1 = a.lon * d2r
        let p2 = asin(sin(p1) * cos(dr) + cos(p1) * sin(dr) * cos(b))
        let l2 = l1 + atan2(sin(b) * sin(dr) * cos(p1), cos(dr) - sin(p1) * sin(p2))
        return Point(lat: p2 * r2d, lon: normalizeLon(l2 * r2d))
    }

    /// Cross-track (signed, NM) and along-track (NM) distance of `p` relative to the great circle a -> b.
    public static func trackOffsets(of p: Point, from a: Point, to b: Point) -> (cross: Double, along: Double) {
        let d13 = distanceNM(a, p) / earthRadiusNM
        let t13 = bearing(a, p) * d2r, t12 = bearing(a, b) * d2r
        let xt = asin(sin(d13) * sin(t13 - t12))
        let at = acos(max(-1, min(1, cos(d13) / max(cos(xt), 1e-12))))
        let sign: Double = cos(t13 - t12) < 0 ? -1 : 1
        return (xt * earthRadiusNM, sign * at * earthRadiusNM)
    }

    /// Points along the great circle (for drawing a route).
    public static func greatCircle(_ a: Point, _ b: Point, segments: Int = 64) -> [Point] {
        let total = distanceNM(a, b)
        guard total > 1, segments > 1 else { return [a, b] }
        let brg = bearing(a, b)
        _ = brg
        var out: [Point] = []
        let p1 = a.lat * d2r, l1 = a.lon * d2r, p2 = b.lat * d2r, l2 = b.lon * d2r
        let d = total / earthRadiusNM
        for i in 0...segments {
            let f = Double(i) / Double(segments)
            let A = sin((1 - f) * d) / sin(d), B = sin(f * d) / sin(d)
            let x = A * cos(p1) * cos(l1) + B * cos(p2) * cos(l2)
            let y = A * cos(p1) * sin(l1) + B * cos(p2) * sin(l2)
            let z = A * sin(p1) + B * sin(p2)
            out.append(Point(lat: atan2(z, sqrt(x * x + y * y)) * r2d, lon: atan2(y, x) * r2d))
        }
        return out
    }

    public static func normalizeLon(_ lon: Double) -> Double {
        var l = lon.truncatingRemainder(dividingBy: 360)
        if l > 180 { l -= 360 }
        if l < -180 { l += 360 }
        return l
    }
}

/// A lat/lon box (may cross the antimeridian when `west > east`).
public struct GeoBox: Equatable, Sendable {
    public var south: Double, west: Double, north: Double, east: Double
    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = max(-85, south); self.north = min(85, north)
        self.west = Geo.normalizeLon(west); self.east = Geo.normalizeLon(east)
        if east - west >= 360 { self.west = -180; self.east = 180 }
    }
    public init(center: Geo.Point, latSpan: Double, lonSpan: Double) {
        self.init(south: center.lat - latSpan / 2, west: center.lon - min(lonSpan, 360) / 2,
                  north: center.lat + latSpan / 2, east: center.lon + min(lonSpan, 360) / 2)
        if lonSpan >= 360 { west = -180; east = 180 }
    }
    public var crossesAntimeridian: Bool { west > east }
    public var lonSpan: Double { crossesAntimeridian ? east + 360 - west : east - west }
    public var latSpan: Double { north - south }
    public var center: Geo.Point { Geo.Point(lat: (south + north) / 2, lon: Geo.normalizeLon(west + lonSpan / 2)) }
    public func contains(_ p: Geo.Point) -> Bool {
        guard p.lat >= south, p.lat <= north else { return false }
        if crossesAntimeridian { return p.lon >= west || p.lon <= east }
        return p.lon >= west && p.lon <= east
    }
    /// Grow by a fraction of the span on every side (for keeping just-offscreen planes).
    public func padded(_ f: Double) -> GeoBox {
        let dl = latSpan * f, dn = lonSpan * f
        if lonSpan + 2 * dn >= 360 { return GeoBox(south: south - dl, west: -180, north: north + dl, east: 180) }
        return GeoBox(south: south - dl, west: west - dn, north: north + dl, east: east + dn)
    }
    /// Square degrees, which is how OpenSky prices a query.
    public var areaSqDeg: Double { latSpan * lonSpan }
}

/// One circular query against the readsb networks (max 250 NM radius).
public struct CoverageCell: Hashable, Sendable {
    public var center: Geo.Point
    public var radiusNM: Double
    public var key: String {
        String(format: "%.2f,%.2f,%.0f", center.lat, center.lon, radiusNM)
    }
}

public enum Coverage {
    public static let maxRadiusNM = 250.0

    /// Circles that cover the box, nearest the middle first. Small views get one tight circle (less data,
    /// faster refresh); bigger views get a hex grid of 250 NM circles. Returns at most `limit` cells.
    public static func cells(for box: GeoBox, limit: Int = 64) -> (cells: [CoverageCell], complete: Bool) {
        let c = box.center
        let corners = [Geo.Point(lat: box.north, lon: box.west), Geo.Point(lat: box.north, lon: box.east),
                       Geo.Point(lat: box.south, lon: box.west), Geo.Point(lat: box.south, lon: box.east)]
        let halfDiag = corners.map { Geo.distanceNM(c, $0) }.max() ?? 0
        if halfDiag <= maxRadiusNM {
            // Round up to a step so tiny pans reuse the same cell instead of a new request every frame.
            let r = min(maxRadiusNM, max(10, (halfDiag * 1.08 / 5).rounded(.up) * 5))
            return ([CoverageCell(center: snap(c, radius: r), radiusNM: r)], true)
        }
        // Hex grid of 250 NM circles. Rows 1.35 R apart, columns 1.6 R apart: every point is inside a circle with a
        // margin (pure hex tiling is 1.5 R x 1.73 R with zero margin, and the sphere eats that).
        let R = maxRadiusNM
        let rowStepNM = R * 1.35
        let colStepNM = R * 1.6
        var out: [CoverageCell] = []
        let nmPerDegLat = 60.0
        let halfRowDeg = rowStepNM / 2 / nmPerDegLat
        var lat = box.south + halfRowDeg * 0.8
        var row = 0
        let latStop = box.north
        while lat - halfRowDeg * 0.8 < latStop + 0.01 {
            let clampedLat = min(max(lat, -84), 84)
            // Space columns by the row's equator-most edge, where a degree of longitude is longest.
            let edgeLat = abs(clampedLat) - halfRowDeg <= 0 ? 0 : abs(clampedLat) - halfRowDeg
            let nmPerDegLon = max(1, 60 * cos(edgeLat * Double.pi / 180))
            let stepDeg = colStepNM / nmPerDegLon
            let offset = row % 2 == 0 ? 0 : stepDeg / 2
            let span = box.lonSpan
            var x = -stepDeg / 2 + offset
            while x <= span + stepDeg / 2 {
                let lon = Geo.normalizeLon(box.west + x)
                out.append(CoverageCell(center: Geo.Point(lat: clampedLat, lon: lon), radiusNM: R))
                x += stepDeg
            }
            lat += rowStepNM / nmPerDegLat
            row += 1
            if out.count > 4000 { break }
        }
        out.sort { Geo.distanceNM($0.center, c) < Geo.distanceNM($1.center, c) }
        let complete = out.count <= limit
        return (Array(out.prefix(limit)), complete)
    }

    /// Snap a center to a grid a tenth of the radius wide.
    static func snap(_ p: Geo.Point, radius: Double) -> Geo.Point {
        let stepDeg = max(0.05, radius / 60 / 8)
        return Geo.Point(lat: (p.lat / stepDeg).rounded() * stepDeg, lon: (p.lon / stepDeg).rounded() * stepDeg)
    }
}

/// Moves a plane forward from its last report so the map stays live between updates, and blends out the jump
/// when a fresh report lands somewhere slightly different from where we guessed.
public enum Motion {
    /// Never extrapolate further than this (a plane that stopped reporting shouldn't fly off forever).
    public static let maxExtrapolation: TimeInterval = 75

    public static func predicted(_ a: Aircraft, at t: Date) -> Geo.Point {
        let base = Geo.Point(lat: a.lat, lon: a.lon)
        guard !a.onGround || (a.groundSpeedKt ?? 0) > 3,
              let gs = a.groundSpeedKt, gs > 1, let trk = a.trackDeg else { return base }
        let dt = min(max(0, t.timeIntervalSince(a.positionTime)), maxExtrapolation)
        return Geo.destination(base, bearingDeg: trk, distanceNM: gs * dt / 3600)
    }

    /// Predicted altitude (vertical rate applied, clamped to sensible bounds).
    public static func predictedAltitude(_ a: Aircraft, at t: Date) -> Int? {
        guard let alt = a.altitudeFt else { return nil }
        guard let vr = a.verticalRateFpm, abs(vr) > 100 else { return alt }
        let dt = min(max(0, t.timeIntervalSince(a.positionTime)), 30)
        return max(0, alt + Int(Double(vr) * dt / 60))
    }

    /// Display offset (degrees) that decays to zero over `blend` seconds after an update, so a correction
    /// glides instead of jumping. Jumps bigger than `snapNM` are not smoothed (it's a different fix, not drift).
    public struct Correction: Sendable, Equatable {
        public var dLat: Double
        public var dLon: Double
        public var start: Date
        public static let none = Correction(dLat: 0, dLon: 0, start: .distantPast)

        public static let blend: TimeInterval = 1.6
        public static let snapNM = 3.0

        public static func between(shown: Geo.Point, newPrediction: Geo.Point, at t: Date) -> Correction {
            guard Geo.distanceNM(shown, newPrediction) < snapNM else { return .none }
            var dLon = shown.lon - newPrediction.lon
            if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
            return Correction(dLat: shown.lat - newPrediction.lat, dLon: dLon, start: t)
        }

        public func apply(to p: Geo.Point, at t: Date) -> Geo.Point {
            let e = t.timeIntervalSince(start)
            guard e < Self.blend, e >= 0 else { return p }
            let k = 1 - e / Self.blend
            let w = k * k * (3 - 2 * k)   // smoothstep: eases out
            return Geo.Point(lat: p.lat + dLat * w, lon: Geo.normalizeLon(p.lon + dLon * w))
        }
    }
}


/// Published routes come from schedules keyed by flight number, and flight numbers get reused, so roughly half the
/// routes returned for planes in the air don't match the plane (2026-11-26 sample: a plane over Georgia listed as
/// Seattle to Las Vegas). Only show a route when the plane is near the line between the airports AND, away from
/// either airport, flying roughly toward the destination.
public enum RouteCheck {
    public static func fits(plane p: Geo.Point, trackDeg: Double?, onGround: Bool, origin o: Geo.Point, destination d: Geo.Point) -> Bool {
        let total = Geo.distanceNM(o, d)
        guard total > 20 else { return false }
        let off = Geo.trackOffsets(of: p, from: o, to: d)
        let crossLimit = max(100, min(total * 0.12, 450))
        guard abs(off.cross) <= crossLimit, off.along > -100, off.along < total + 100 else { return false }
        if onGround { return Geo.distanceNM(p, o) < 15 || Geo.distanceNM(p, d) < 15 }
        let toDest = Geo.distanceNM(p, d), fromOrigin = Geo.distanceNM(p, o)
        if let trk = trackDeg, toDest > 80, fromOrigin > 80 {
            let want = Geo.bearing(p, d)
            let diff = abs(((trk - want) + 540).truncatingRemainder(dividingBy: 360) - 180)
            if diff > 75 { return false }
        }
        return true
    }
}


/// Web Mercator in Apple's MKMapPoint units (world = 268,435,456 points wide), without MapKit.
public enum Mercator {
    public static let worldWidth = 268_435_456.0
    public static func point(lat: Double, lon: Double) -> (x: Double, y: Double) {
        let s = sin(min(max(lat, -85.05112878), 85.05112878) * .pi / 180)
        return ((lon + 180) / 360 * worldWidth, (0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * worldWidth)
    }
}


/// Decides what route to show for a tapped flight.
///
/// Published routes (adsbdb) are keyed by flight number, and airlines reuse flight numbers for different trips, so on
/// 2026-11-27 the listed origin was wrong for 11 of 12 flights checked against where they really took off. The plane's
/// own path (adsb.lol trace) shows where THIS flight took off, so:
/// - path take-off airport = listed origin (or the listed midpoint) -> show the published route (confirmed)
/// - path take-off airport known but different -> show only where it took off (the published destination is for
///   some other trip)
/// - no take-off seen (first heard already high, e.g. arriving from the ocean) -> show the published route only if
///   the plane is on its line and flying toward its destination (RouteCheck)
public enum RouteResolver {
    /// Where the destination came from (shown small on the card).
    public enum Source: String, Sendable { case aircraftMessages, schedule, approach }

    public enum Result: Equatable, Sendable {
        case confirmed(origin: Airport, destination: Airport, source: Source)   // matches where this flight took off
        case plausible(origin: Airport, destination: Airport, source: Source)   // no take-off seen; fits position + heading
        case originOnly(origin: Airport, since: Date)                           // took off here; destination not known
        case unknown

        public var origin: Airport? {
            switch self { case .confirmed(let o, _, _), .plausible(let o, _, _), .originOnly(let o, _): return o; case .unknown: return nil }
        }
        public var destination: Airport? {
            switch self { case .confirmed(_, let d, _), .plausible(_, let d, _): return d; default: return nil }
        }
        public var source: Source? {
            switch self { case .confirmed(_, _, let s), .plausible(_, _, let s): return s; default: return nil }
        }
    }

    public struct Takeoff: Equatable, Sendable {
        public var airport: Airport
        public var time: Date
    }

    /// Where the current flight leg began: its first point on the ground, or low and close to an airport.
    public static func takeoff(from track: [TrackPoint], airports: [Airport]) -> Takeoff? {
        guard let first = track.first else { return nil }
        // Use the last ground point before it got airborne (taxi), else the first point if it's still low.
        var start = first
        if first.onGround, let lastGround = track.prefix(400).last(where: \.onGround) { start = lastGround }
        let low = start.onGround || (start.altitudeFt ?? 99_999) <= 6_000
        guard low else { return nil }
        let p = Geo.Point(lat: start.lat, lon: start.lon)
        let limit = start.onGround ? 6.0 : 14.0
        var best: (Airport, Double)?
        for a in airports where abs(a.lat - p.lat) < 0.5 {
            let d = Geo.distanceNM(p, Geo.Point(lat: a.lat, lon: a.lon))
            if d < limit, best == nil || d < best!.1 || (d < best!.1 + 2 && a.isMajor && !best!.0.isMajor) { best = (a, d) }
        }
        return best.map { Takeoff(airport: $0.0, time: start.time) }
    }

    /// Away from both airports, the plane must be flying roughly toward the destination (within 100 degrees).
    static func heading(_ trk: Double?, from p: Geo.Point, onGround: Bool, toward d: Airport, awayFrom o: Airport) -> Bool {
        guard let trk, !onGround else { return true }
        let dp = Geo.Point(lat: d.lat, lon: d.lon), op = Geo.Point(lat: o.lat, lon: o.lon)
        guard Geo.distanceNM(p, dp) > 80, Geo.distanceNM(p, op) > 40 else { return true }
        let diff = abs(((trk - Geo.bearing(p, dp)) + 540).truncatingRemainder(dividingBy: 360) - 180)
        return diff <= 100
    }

    static func same(_ a: Airport?, _ b: Airport?) -> Bool {
        guard let a, let b else { return false }
        if !a.icao.isEmpty, a.icao == b.icao { return true }
        if !a.iata.isEmpty, a.iata == b.iata { return true }
        // Same field under two codes (rare): within 3 NM.
        return Geo.distanceNM(Geo.Point(lat: a.lat, lon: a.lon), Geo.Point(lat: b.lat, lon: b.lon)) < 3
    }

    /// `takeoff`: nil = path not loaded yet or no take-off in it. `pathChecked`: the path lookup has finished.
    /// `live`: today's route from the plane's own messages (origin, destination), if Airframes has it.
    /// `approach`: the airport the plane is visibly landing at, if any (see `landingAirport`).
    public static func resolve(route: FlightRoute?, live: (Airport, Airport)? = nil, approach: Airport? = nil,
                               takeoff: Takeoff?, pathChecked: Bool,
                               plane: Geo.Point, trackDeg: Double?, onGround: Bool) -> Result? {
        // Candidate routes, best source first: the aircraft's own messages, then the published schedule.
        var cands: [(Airport, Airport, Source, Airport?)] = []
        if let (o, d) = live { cands.append((o, d, .aircraftMessages, nil)) }
        if let r = route, let o = r.origin, let d = r.destination { cands.append((o, d, .schedule, r.midpoint)) }

        if let t = takeoff {
            for (o, d, src, mid) in cands {
                var leg: (Airport, Airport)?
                if same(o, t.airport) { leg = (o, mid ?? d) }                   // two-leg route: this leg ends at the midpoint
                else if let m = mid, same(m, t.airport) { leg = (m, d) }
                if let (lo, ld) = leg, heading(trackDeg, from: plane, onGround: onGround, toward: ld, awayFrom: lo) {
                    return .confirmed(origin: lo, destination: ld, source: src)
                }
            }
            if let a = approach, !same(a, t.airport) { return .confirmed(origin: t.airport, destination: a, source: .approach) }
            return .originOnly(origin: t.airport, since: t.time)
        }
        // No take-off point (yet): a candidate must fit the plane's position and heading.
        for (o, d, src, _) in cands where RouteCheck.fits(plane: plane, trackDeg: trackDeg, onGround: onGround,
                                                          origin: Geo.Point(lat: o.lat, lon: o.lon), destination: Geo.Point(lat: d.lat, lon: d.lon)) {
            if let a = approach, !same(a, d) { continue }        // visibly landing somewhere else
            return .plausible(origin: o, destination: d, source: src)
        }
        return pathChecked ? .unknown : nil      // nil = still waiting for the path
    }

    /// The airport a plane is visibly landing at: low (under 7,000 ft above the field), descending, within 30 NM,
    /// and pointed at it (within 25 degrees). Observed now, not predicted.
    public static func landingAirport(plane p: Geo.Point, altitudeFt: Int?, verticalRateFpm: Int?, trackDeg: Double?,
                                      onGround: Bool, airports: [Airport]) -> Airport? {
        guard !onGround, let alt = altitudeFt, let vr = verticalRateFpm, vr < -300, let trk = trackDeg else { return nil }
        var best: (Airport, Double)?
        for a in airports where abs(a.lat - p.lat) < 0.6 {
            let ap = Geo.Point(lat: a.lat, lon: a.lon)
            let d = Geo.distanceNM(p, ap)
            guard d < 30, alt - a.elevationFt < 7_000 else { continue }
            let off = abs(((trk - Geo.bearing(p, ap)) + 540).truncatingRemainder(dividingBy: 360) - 180)
            guard off < 25 || d < 3 else { continue }
            // Expected height on a normal 3-degree descent: ~320 ft per NM. Way above that = not landing here yet.
            guard Double(alt - a.elevationFt) < d * 320 + 2_500 else { continue }
            if best == nil || d < best!.1 { best = (a, d) }
        }
        return best?.0
    }
}
