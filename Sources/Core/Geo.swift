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
