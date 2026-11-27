import Foundation

/// Turns each public network's JSON into `Aircraft`. Every decoder skips rows with no position.
/// All three ADS-B networks run readsb, so adsb.fi and adsb.lol share one decoder; OpenSky uses arrays.
public enum FeedDecoder {

    public struct Result: Sendable {
        public var aircraft: [Aircraft]
        public var serverTime: Date?
    }

    public enum DecodeError: Error, LocalizedError {
        case notJSON, unexpectedShape(String)
        public var errorDescription: String? {
            switch self {
            case .notJSON: return "The server didn't send flight data."
            case .unexpectedShape(let s): return "The server sent data in a shape this app doesn't know (\(s))."
            }
        }
    }

    // MARK: readsb (adsb.fi v3/v2, adsb.lol v2)

    public static func readsb(_ data: Data, feed: FeedSource, fetchedAt: Date = Date()) throws -> Result {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DecodeError.notJSON }
        guard let rows = (obj["ac"] ?? obj["aircraft"]) as? [[String: Any]] else {
            if let msg = obj["msg"] as? String, msg != "No error" { throw DecodeError.unexpectedShape(msg) }
            return Result(aircraft: [], serverTime: nil)
        }
        let serverTime = (obj["now"] as? Double).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) }
        var out: [Aircraft] = []
        out.reserveCapacity(rows.count)
        for r in rows {
            guard let hex = (r["hex"] as? String)?.lowercased(),
                  let lat = num(r["lat"]) ?? num((r["lastPosition"] as? [String: Any])?["lat"]),
                  let lon = num(r["lon"]) ?? num((r["lastPosition"] as? [String: Any])?["lon"]),
                  abs(lat) <= 90, abs(lon) <= 180 else { continue }
            // Owners who opted out through the FAA's privacy programs (LADD = "limit aircraft data displayed",
            // PIA = privacy ICAO address) are left out entirely, the same as FlightRadar24 and FlightAware do.
            let flags = int(r["dbFlags"]) ?? 0
            if flags & (8 | 4) != 0 { continue }
            let seenPos = num(r["seen_pos"]) ?? num((r["lastPosition"] as? [String: Any])?["seen_pos"]) ?? num(r["seen"]) ?? 0
            var onGround = false
            var alt: Int?
            if let s = r["alt_baro"] as? String { onGround = (s == "ground") } else { alt = int(r["alt_baro"]) }
            let callsign = clean(r["flight"] as? String)
            let ac = Aircraft(
                hex: hex,
                callsign: callsign,
                registration: clean(r["r"] as? String),
                typeCode: clean(r["t"] as? String),
                typeName: clean(r["desc"] as? String),
                owner: clean(r["ownOp"] as? String),
                year: clean(r["year"] as? String),
                category: clean(r["category"] as? String),
                lat: lat, lon: lon,
                altitudeFt: alt,
                geoAltitudeFt: int(r["alt_geom"]),
                onGround: onGround,
                groundSpeedKt: num(r["gs"]),
                trackDeg: num(r["track"]) ?? num(r["true_heading"]) ?? num(r["mag_heading"]),
                verticalRateFpm: int(r["baro_rate"]) ?? int(r["geom_rate"]),
                squawk: clean(r["squawk"] as? String),
                emergency: clean(r["emergency"] as? String),
                military: flags & 1 == 1,
                positionSource: PositionSource(readsbType: r["type"] as? String),
                feed: feed,
                positionTime: fetchedAt.addingTimeInterval(-max(0, min(seenPos, 600))),
                rssi: num(r["rssi"]),
                messages: int(r["messages"]))
            out.append(ac)
        }
        return Result(aircraft: out, serverTime: serverTime)
    }

    // MARK: helpers

    static func num(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: return d.isFinite ? d : nil
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }
    static func int(_ v: Any?) -> Int? { num(v).map { Int($0.rounded()) } }
    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Route, photo, track, weather

public struct Airport: Identifiable, Hashable, Sendable {
    public var id: String { icao }
    public var icao: String
    public var iata: String
    public var name: String
    public var city: String
    public var country: String
    public var lat: Double
    public var lon: Double
    public var elevationFt: Int
    public var isMajor: Bool
    public var runwayCount: Int
    public var longestRunwayFt: Int
    public var runways: [String]

    public init(icao: String, iata: String, name: String, city: String, country: String, lat: Double, lon: Double,
                elevationFt: Int = 0, isMajor: Bool = false, runwayCount: Int = 0, longestRunwayFt: Int = 0,
                runways: [String] = []) {
        self.icao = icao; self.iata = iata; self.name = name; self.city = city; self.country = country
        self.lat = lat; self.lon = lon; self.elevationFt = elevationFt; self.isMajor = isMajor
        self.runwayCount = runwayCount; self.longestRunwayFt = longestRunwayFt; self.runways = runways
    }

    /// "ATL" when there is one, else the ICAO code.
    public var code: String { iata.isEmpty ? icao : iata }
}

public struct FlightRoute: Equatable, Sendable {
    public var callsign: String
    public var iataFlight: String?     // "DL500"
    public var airlineName: String?
    public var airlineICAO: String?
    public var origin: Airport?
    public var destination: Airport?
    /// Some published routes are two legs (origin -> midpoint -> destination).
    public var midpoint: Airport? = nil
}

public struct AircraftPhoto: Equatable, Sendable {
    public var thumbnail: URL
    public var large: URL?
    public var photographer: String?
    public var link: URL?
}

public struct TrackPoint: Equatable, Sendable {
    public var time: Date
    public var lat: Double
    public var lon: Double
    public var altitudeFt: Int?
    public var onGround: Bool
}

public struct AirportWeather: Equatable, Sendable {
    public var raw: String
    public var category: String?   // VFR / MVFR / IFR / LIFR
    public var tempC: Double?
    public var windDir: Int?
    public var windKt: Int?
    public var gustKt: Int?
    public var visibility: String?
    public var cover: String?
    public var observed: Date?
    public var weather: String?    // "-RA"
}

public enum DetailDecoder {
    /// api.adsbdb.com/v0/callsign/<cs>; "unknown callsign" -> nil.
    public static func route(_ data: Data) -> FlightRoute? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resp = obj["response"] as? [String: Any],
              let fr = resp["flightroute"] as? [String: Any] else { return nil }
        func airport(_ a: Any?) -> Airport? {
            guard let a = a as? [String: Any], let icao = a["icao_code"] as? String else { return nil }
            return Airport(icao: icao, iata: (a["iata_code"] as? String) ?? "", name: (a["name"] as? String) ?? icao,
                           city: (a["municipality"] as? String) ?? "", country: (a["country_iso_name"] as? String) ?? "",
                           lat: FeedDecoder.num(a["latitude"]) ?? 0, lon: FeedDecoder.num(a["longitude"]) ?? 0,
                           elevationFt: FeedDecoder.int(a["elevation"]) ?? 0)
        }
        let airline = fr["airline"] as? [String: Any]
        return FlightRoute(callsign: (fr["callsign"] as? String) ?? "",
                           iataFlight: fr["callsign_iata"] as? String,
                           airlineName: airline?["name"] as? String,
                           airlineICAO: airline?["icao"] as? String,
                           origin: airport(fr["origin"]), destination: airport(fr["destination"]),
                           midpoint: airport(fr["midpoint"]))
    }

    /// api.planespotters.net/pub/photos/hex/<hex>
    public static func photo(_ data: Data) -> AircraftPhoto? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (obj["photos"] as? [[String: Any]])?.first,
              let thumb = ((first["thumbnail_large"] ?? first["thumbnail"]) as? [String: Any])?["src"] as? String,
              let url = URL(string: thumb) else { return nil }
        let large = (first["thumbnail_large"] as? [String: Any])?["src"] as? String
        return AircraftPhoto(thumbnail: url, large: large.flatMap(URL.init(string:)),
                             photographer: first["photographer"] as? String,
                             link: (first["link"] as? String).flatMap(URL.init(string:)))
    }

    /// api.adsb.lol/1/trace/full/<hex> (readsb trace): rows are [secondsAfterTimestamp, lat, lon, alt ft | "ground",
    /// gs, track, flags, ...]. flags & 2 marks the start of a new flight leg, so only the CURRENT flight is kept.
    /// Planes flagged for privacy (dbFlags LADD/PIA) return no points.
    public static func trace(_ data: Data) -> [TrackPoint] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = FeedDecoder.num(obj["timestamp"]),
              let rows = obj["trace"] as? [[Any]] else { return [] }
        if let f = FeedDecoder.int(obj["dbFlags"]), f & (8 | 4) != 0 { return [] }
        var start = 0
        for (i, r) in rows.enumerated() where r.count > 6 {
            if let f = FeedDecoder.int(r[6]), f & 2 != 0 { start = i }
        }
        var out: [TrackPoint] = []
        out.reserveCapacity(rows.count - start)
        for r in rows[start...] where r.count >= 6 {
            guard let dt = FeedDecoder.num(r[0]), let lat = FeedDecoder.num(r[1]), let lon = FeedDecoder.num(r[2]) else { continue }
            let ground = (r[3] as? String) == "ground"
            out.append(TrackPoint(time: Date(timeIntervalSince1970: base + dt), lat: lat, lon: lon,
                                  altitudeFt: ground ? nil : FeedDecoder.int(r[3]), onGround: ground))
        }
        return out
    }

    /// aviationweather.gov/api/data/metar?ids=<icao>&format=json
    public static func metar(_ data: Data, icao: String) -> AirportWeather? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let m = arr.first(where: { ($0["icaoId"] as? String) == icao }) ?? arr.first,
              let raw = m["rawOb"] as? String else { return nil }
        let vis: String? = {
            if let s = m["visib"] as? String { return s }
            if let d = FeedDecoder.num(m["visib"]) { return d == d.rounded() ? "\(Int(d))" : String(format: "%.1f", d) }
            return nil
        }()
        return AirportWeather(raw: raw, category: m["fltCat"] as? String, tempC: FeedDecoder.num(m["temp"]),
                              windDir: FeedDecoder.int(m["wdir"]), windKt: FeedDecoder.int(m["wspd"]),
                              gustKt: FeedDecoder.int(m["wgst"]), visibility: vis, cover: m["cover"] as? String,
                              observed: FeedDecoder.num(m["obsTime"]).map { Date(timeIntervalSince1970: $0) },
                              weather: m["wxString"] as? String)
    }
}


/// Today's route for one flight, read from the aircraft's own ACARS messages (Airframes community network).
public struct LiveRoute: Equatable, Sendable {
    public var tail: String              // normalized: uppercase, no dash ("N873UA", "XAVUB")
    public var flightIata: String?       // "UA758" (leading zeros removed)
    public var departure: String         // ICAO "KATL"
    public var destination: String       // ICAO "SEQM"
    public var lat: Double?
    public var lon: Double?
    public var updated: Date?
}

public enum AirframesDecoder {
    /// api.airframes.io/v1/airframes/flights/active/arrdep: every active flight with both airports known.
    public static func arrdep(_ data: Data) -> [LiveRoute] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [LiveRoute] = []
        out.reserveCapacity(rows.count)
        for r in rows {
            guard let dep = r["departingAirport"] as? String, let dst = r["destinationAirport"] as? String,
                  dep.count == 4, dst.count == 4, dep != dst else { continue }
            let tail = ((r["airframe"] as? [String: Any])?["tail"] as? String).map(normalizeTail) ?? ""
            var fi = ((r["flightIata"] as? String) ?? (r["flight"] as? String))?.uppercased()
            if let f = fi, f.count >= 3 {
                let code = String(f.prefix(2)), num = f.dropFirst(2).drop(while: { $0 == "0" })
                fi = num.isEmpty ? nil : code + num
            }
            guard !tail.isEmpty || fi != nil else { continue }
            out.append(LiveRoute(tail: tail, flightIata: fi, departure: dep, destination: dst,
                                 lat: FeedDecoder.num(r["latitude"]), lon: FeedDecoder.num(r["longitude"]),
                                 updated: (r["updatedAt"] as? String).flatMap { iso.date(from: $0) }))
        }
        return out
    }

    public static func normalizeTail(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }
}

/// Lookup table over one download of the Airframes list.
public struct LiveRouteIndex: Sendable {
    public private(set) var byTail: [String: LiveRoute] = [:]
    public private(set) var byFlight: [String: [LiveRoute]] = [:]
    public var count: Int { byTail.count }
    public init(_ routes: [LiveRoute] = []) {
        for r in routes {
            if !r.tail.isEmpty, (byTail[r.tail]?.updated ?? .distantPast) <= (r.updated ?? .distantPast) { byTail[r.tail] = r }
            if let f = r.flightIata { byFlight[f, default: []].append(r) }
        }
    }

    /// By registration first; else by flight number (e.g. DAL500 -> DL500) when exactly one such flight is near the plane.
    public func route(registration: String?, iataFlight: String?, near p: Geo.Point) -> LiveRoute? {
        if let reg = registration, let r = byTail[AirframesDecoder.normalizeTail(reg)] { return r }
        guard let f = iataFlight, let cands = byFlight[f] else { return nil }
        let near = cands.filter { r in
            guard let la = r.lat, let lo = r.lon else { return false }
            return Geo.distanceNM(p, Geo.Point(lat: la, lon: lo)) < 150
        }
        return near.count == 1 ? near[0] : nil
    }
}
