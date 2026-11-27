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
            let seenPos = num(r["seen_pos"]) ?? num((r["lastPosition"] as? [String: Any])?["seen_pos"]) ?? num(r["seen"]) ?? 0
            var onGround = false
            var alt: Int?
            if let s = r["alt_baro"] as? String { onGround = (s == "ground") } else { alt = int(r["alt_baro"]) }
            let flags = int(r["dbFlags"]) ?? 0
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

    // MARK: OpenSky /states/all

    /// OpenSky's emitter categories (extended=1) mapped to the ADS-B letters readsb uses.
    static let openSkyCategory: [Int: String] = [2: "A1", 3: "A2", 4: "A3", 5: "A4", 6: "A5", 7: "A6", 8: "A7",
                                                 9: "B1", 10: "B2", 11: "B3", 12: "B4", 14: "B6", 15: "B7",
                                                 16: "C1", 17: "C2", 18: "C3", 19: "C4", 20: "C5"]

    public static func openSky(_ data: Data, fetchedAt: Date = Date()) throws -> Result {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DecodeError.notJSON }
        let time = num(obj["time"]).map { Date(timeIntervalSince1970: $0) }
        guard let states = obj["states"] as? [[Any]] else { return Result(aircraft: [], serverTime: time) }
        let ref = time ?? fetchedAt
        var out: [Aircraft] = []
        for s in states where s.count >= 17 {
            guard let hex = (s[0] as? String)?.lowercased(), let lon = num(s[5]), let lat = num(s[6]) else { continue }
            let posTime = num(s[3]).map { Date(timeIntervalSince1970: $0) } ?? ref
            // Shift the server's clock onto ours so "age" stays right even if the phone clock is off.
            let age = max(0, ref.timeIntervalSince(posTime))
            let source: PositionSource
            switch int(s[16]) ?? 0 { case 0: source = .adsb; case 2: source = .mlat; default: source = .other }
            let cat = s.count > 17 ? int(s[17]).flatMap { openSkyCategory[$0] } : nil
            out.append(Aircraft(
                hex: hex,
                callsign: clean(s[1] as? String),
                category: cat,
                lat: lat, lon: lon,
                altitudeFt: num(s[7]).map { Int(($0 * 3.28084).rounded()) },
                geoAltitudeFt: num(s[13]).map { Int(($0 * 3.28084).rounded()) },
                onGround: (s[8] as? Bool) ?? false,
                groundSpeedKt: num(s[9]).map { $0 * 1.943844 },
                trackDeg: num(s[10]),
                verticalRateFpm: num(s[11]).map { Int(($0 * 196.8504).rounded()) },
                squawk: clean(s[14] as? String),
                positionSource: source,
                feed: .opensky,
                positionTime: fetchedAt.addingTimeInterval(-min(age, 600))))
        }
        return Result(aircraft: out, serverTime: time)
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
                           origin: airport(fr["origin"]), destination: airport(fr["destination"]))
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

    /// opensky-network.org/api/tracks/all?icao24=<hex>&time=0 (path rows: time, lat, lon, baro alt m, track, ground)
    public static func track(_ data: Data) -> [TrackPoint] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = obj["path"] as? [[Any]] else { return [] }
        return path.compactMap { p in
            guard p.count >= 6, let t = FeedDecoder.num(p[0]), let lat = FeedDecoder.num(p[1]),
                  let lon = FeedDecoder.num(p[2]) else { return nil }
            return TrackPoint(time: Date(timeIntervalSince1970: t), lat: lat, lon: lon,
                              altitudeFt: FeedDecoder.num(p[3]).map { Int(($0 * 3.28084).rounded()) },
                              onGround: (p[5] as? Bool) ?? false)
        }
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
