import Foundation

/// Bundled public reference data: airports (OurAirports, public domain) and airlines (OpenFlights, ODbL).
public final class Catalog: @unchecked Sendable {
    public let airports: [Airport]
    public let airlinesByICAO: [String: Airline]
    public let airlinesByIATA: [String: Airline]
    private let airportByICAO: [String: Airport]
    private let airportByIATA: [String: Airport]

    public struct Airline: Hashable, Sendable {
        public var icao: String
        public var name: String
        public var iata: String
        public var country: String
        public var radio: String
    }

    public init(airportsJSON: Data, airlinesJSON: Data) {
        var aps: [Airport] = []
        if let o = try? JSONSerialization.jsonObject(with: airportsJSON) as? [String: Any], let rows = o["rows"] as? [[Any]] {
            for r in rows where r.count >= 12 {
                aps.append(Airport(icao: r[0] as? String ?? "", iata: r[1] as? String ?? "", name: r[2] as? String ?? "",
                                   city: r[3] as? String ?? "", country: r[4] as? String ?? "",
                                   lat: FeedDecoder.num(r[5]) ?? 0, lon: FeedDecoder.num(r[6]) ?? 0,
                                   elevationFt: FeedDecoder.int(r[7]) ?? 0, isMajor: FeedDecoder.int(r[8]) == 1,
                                   runwayCount: FeedDecoder.int(r[9]) ?? 0, longestRunwayFt: FeedDecoder.int(r[10]) ?? 0,
                                   runways: r[11] as? [String] ?? []))
            }
        }
        airports = aps
        var byI: [String: Airport] = [:], byA: [String: Airport] = [:]
        for a in aps {
            byI[a.icao] = a
            if !a.iata.isEmpty, byA[a.iata] == nil || a.isMajor { byA[a.iata] = a }
        }
        airportByICAO = byI; airportByIATA = byA
        var li: [String: Airline] = [:], la: [String: Airline] = [:]
        if let o = try? JSONSerialization.jsonObject(with: airlinesJSON) as? [String: Any], let rows = o["rows"] as? [[Any]] {
            for r in rows where r.count >= 5 {
                let a = Airline(icao: r[0] as? String ?? "", name: r[1] as? String ?? "", iata: r[2] as? String ?? "",
                                country: r[3] as? String ?? "", radio: r[4] as? String ?? "")
                li[a.icao] = a
                if !a.iata.isEmpty, la[a.iata] == nil { la[a.iata] = a }
            }
        }
        // Airlines that share an IATA code: prefer the big, well-known operator.
        for (iata, icao) in Self.iataPreferred { if let a = li[icao] { la[iata] = a } }
        airlinesByICAO = li; airlinesByIATA = la
    }

    static let iataPreferred: [String: String] = [
        "DL": "DAL", "AA": "AAL", "UA": "UAL", "WN": "SWA", "B6": "JBU", "AS": "ASA", "NK": "NKS", "F9": "FFT",
        "BA": "BAW", "LH": "DLH", "AF": "AFR", "KL": "KLM", "EK": "UAE", "QR": "QTR", "AC": "ACA", "FX": "FDX",
        "5X": "UPS", "G4": "AAY", "HA": "HAL", "SY": "SCX", "QF": "QFA", "NH": "ANA", "JL": "JAL", "SQ": "SIA",
        "CX": "CPA", "TK": "THY", "IB": "IBE", "FR": "RYR", "U2": "EZY", "W6": "WZZ", "LX": "SWR", "OS": "AUA",
        "AZ": "ITY", "EY": "ETD", "VS": "VIR", "AM": "AMX", "LA": "LAN", "AV": "AVA", "CM": "CMP", "WS": "WJA",
        "OO": "SKW", "YX": "RPA", "9E": "EDV", "MQ": "ENY", "OH": "JIA", "YV": "ASH", "QX": "QXE", "PT": "PDT",
    ]

    public static func bundled() -> Catalog {
        func load(_ name: String) -> Data {
            for b in [Bundle.main, Bundle(for: Catalog.self)] {
                if let u = b.url(forResource: name, withExtension: "json"), let d = try? Data(contentsOf: u) { return d }
            }
            return Data()
        }
        return Catalog(airportsJSON: load("airports"), airlinesJSON: load("airlines"))
    }

    public func airport(code: String) -> Airport? {
        let c = code.uppercased()
        return c.count == 3 ? (airportByIATA[c] ?? airportByICAO[c]) : (airportByICAO[c] ?? airportByIATA[c])
    }

    /// "DAL500" -> Delta Air Lines. Callsigns that are registrations (N125Q) have no airline.
    public func airline(forCallsign cs: String?) -> Airline? {
        guard let cs, cs.count >= 4 else { return nil }
        let p = String(cs.prefix(3)).uppercased()
        guard p.allSatisfy(\.isLetter), cs.dropFirst(3).first?.isNumber == true else { return nil }
        return airlinesByICAO[p]
    }

    /// "DAL500" -> "DL500" (the form airlines print on tickets), when the airline has an IATA code.
    public func iataFlight(forCallsign cs: String) -> String? {
        guard let a = airline(forCallsign: cs), !a.iata.isEmpty else { return nil }
        let num = cs.dropFirst(3).drop(while: { $0 == "0" })
        guard !num.isEmpty, num.allSatisfy({ $0.isNumber || $0.isLetter }) else { return nil }
        return a.iata + num
    }

    /// "DL500" / "DL 500" -> "DAL500" (callsign form) when we know the airline; otherwise nil.
    public func callsign(fromFlightNumber s: String) -> String? {
        let t = s.uppercased().replacingOccurrences(of: " ", with: "")
        guard t.count >= 3, t.count <= 7 else { return nil }
        let code = String(t.prefix(2)), rest = t.dropFirst(2)
        guard !rest.isEmpty, rest.allSatisfy({ $0.isNumber || $0.isLetter }), rest.first!.isNumber,
              let a = airlinesByIATA[code] else { return nil }
        return a.icao + rest.drop(while: { $0 == "0" })
    }

    public func nearestAirports(to p: Geo.Point, limit: Int = 8, majorOnly: Bool = false) -> [Airport] {
        airports.lazy.filter { !majorOnly || $0.isMajor }
            .map { ($0, Geo.distanceNM(p, Geo.Point(lat: $0.lat, lon: $0.lon))) }
            .sorted { $0.1 < $1.1 }.prefix(limit).map(\.0)
    }

    /// Exact codes first, then name/city prefix, then contains. Within each group: closer to `near` first
    /// (the map's center), then major airports.
    public func searchAirports(_ q: String, near: Geo.Point? = nil, limit: Int = 8) -> [Airport] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return [] }
        let up = t.uppercased(), low = t.lowercased()
        var exact: [Airport] = [], prefix: [Airport] = [], contains: [Airport] = []
        for a in airports {
            if a.iata == up || a.icao == up { exact.append(a); continue }
            let name = a.name.lowercased(), city = a.city.lowercased()
            if city.hasPrefix(low) || name.hasPrefix(low) { prefix.append(a) }
            else if t.count >= 3, name.contains(low) || city.contains(low) { contains.append(a) }
        }
        func score(_ a: Airport) -> Double {
            let d = near.map { Geo.distanceNM($0, Geo.Point(lat: a.lat, lon: a.lon)) } ?? 0
            return d + (a.isMajor ? 0 : 400)   // a big airport 400 NM away ranks with a small one next door
        }
        let rank: (Airport, Airport) -> Bool = { score($0) < score($1) }
        return Array((exact.sorted(by: rank) + prefix.sorted(by: rank) + contains.sorted(by: rank)).prefix(limit))
    }

    public func searchAirlines(_ q: String, limit: Int = 5) -> [Airline] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return [] }
        let up = t.uppercased(), low = t.lowercased()
        var exact: [Airline] = [], prefix: [Airline] = []
        if let a = airlinesByIATA[up] { exact.append(a) }
        if let a = airlinesByICAO[up], !exact.contains(a) { exact.append(a) }
        if t.count >= 3 {
            for a in airlinesByICAO.values where a.name.lowercased().hasPrefix(low) && !exact.contains(a) { prefix.append(a) }
        }
        let known = Set(Self.iataPreferred.values)
        let rank: (Airline, Airline) -> Bool = {
            (known.contains($0.icao) ? 0 : 1, $0.iata.isEmpty ? 1 : 0, $0.name) < (known.contains($1.icao) ? 0 : 1, $1.iata.isEmpty ? 1 : 0, $1.name)
        }
        return Array((exact + prefix.sorted(by: rank)).prefix(limit))
    }
}

/// What a search box string most likely means, so the app knows which worldwide lookup to run.
public enum SearchIntent: Equatable, Sendable {
    case callsign(String)        // DAL500 or a flight number turned into one
    case registration(String)    // N526DN, G-XLEA
    case hex(String)             // a69f90
    case squawk(String)          // 7700
    case text(String)

    public static func parse(_ raw: String, catalog: Catalog?) -> [SearchIntent] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }
        let up = s.uppercased().replacingOccurrences(of: " ", with: "")
        var out: [SearchIntent] = []
        if up.count == 4, up.allSatisfy({ ("0"..."7").contains($0) }) { out.append(.squawk(up)) }
        if up.count == 6, up.allSatisfy(\.isHexDigit), up.contains(where: \.isNumber) {
            out.append(.hex(up.lowercased()))
        }
        // Registrations: N-numbers, or letters-dash-letters (G-XLEA, D-AIMA, C-GOIO, VH-OQA, JA801A).
        if up.range(of: #"^N[1-9][0-9]{0,4}[A-Z]{0,2}$"#, options: .regularExpression) != nil
            || up.range(of: #"^[A-Z0-9]{1,2}-[A-Z0-9]{2,5}$"#, options: .regularExpression) != nil {
            out.append(.registration(up))
        }
        if let cs = catalog?.callsign(fromFlightNumber: up) { out.append(.callsign(cs)) }
        if up.range(of: #"^[A-Z]{3}[0-9][0-9A-Z]{0,4}$"#, options: .regularExpression) != nil { out.append(.callsign(up)) }
        if up.range(of: #"^[A-Z0-9]{2,8}$"#, options: .regularExpression) != nil,
           !out.contains(where: { if case .callsign = $0 { return true }; return false }) {
            out.append(.callsign(up))
        }
        out.append(.text(s))
        var seen = Set<String>()
        return out.filter { seen.insert("\($0)").inserted }
    }
}

/// Units the user can pick; formatting lives here so tests pin it.
public struct Units: Codable, Equatable, Sendable {
    public enum Altitude: String, Codable, CaseIterable, Sendable { case feet, meters }
    public enum Speed: String, Codable, CaseIterable, Sendable { case knots, mph, kmh }
    public enum Distance: String, Codable, CaseIterable, Sendable { case nm, mi, km }
    public var altitude: Altitude = .feet
    public var speed: Speed = .knots
    public var distance: Distance = .nm
    public init(altitude: Altitude = .feet, speed: Speed = .knots, distance: Distance = .nm) {
        self.altitude = altitude; self.speed = speed; self.distance = distance
    }

    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    public func altitude(_ ft: Int?, onGround: Bool = false) -> String {
        if onGround { return "On ground" }
        guard let ft else { return "—" }
        switch altitude {
        case .feet: return "\(Self.grouped(ft)) ft"
        case .meters: return "\(Self.grouped(Int((Double(ft) * 0.3048).rounded()))) m"
        }
    }
    /// Compact map label: "FL350" above 18,000 ft, "4.5k" below; meters: "10.7 km" / "850 m".
    public func altitudeShort(_ ft: Int?, onGround: Bool) -> String {
        if onGround { return "GND" }
        guard let ft else { return "" }
        if altitude == .meters {
            let m = Double(ft) * 0.3048
            return m >= 1000 ? String(format: "%.1f km", m / 1000) : "\(Int(m.rounded())) m"
        }
        if ft >= 18000 { return "FL\(String(format: "%03d", Int((Double(ft) / 100).rounded())))" }
        if ft >= 1000 { return String(format: "%.1fk", Double(ft) / 1000) }
        return "\(ft)"
    }
    public func speed(_ kt: Double?) -> String {
        guard let kt else { return "—" }
        switch speed {
        case .knots: return "\(Int(kt.rounded())) kt"
        case .mph: return "\(Int((kt * 1.150779).rounded())) mph"
        case .kmh: return "\(Int((kt * 1.852).rounded())) km/h"
        }
    }
    public func distance(_ nm: Double) -> String {
        let v: Double, u: String
        switch distance {
        case .nm: v = nm; u = "nm"
        case .mi: v = nm * 1.150779; u = "mi"
        case .km: v = nm * 1.852; u = "km"
        }
        return v < 10 ? String(format: "%.1f %@", v, u) : "\(Self.grouped(Int(v.rounded()))) \(u)"
    }
    public func verticalRate(_ fpm: Int?) -> String {
        guard let fpm, abs(fpm) >= 64 else { return "Level" }
        let arrow = fpm > 0 ? "↑" : "↓"
        if altitude == .meters { return "\(arrow) \(String(format: "%.1f", abs(Double(fpm)) * 0.00508)) m/s" }
        return "\(arrow) \(Self.grouped(abs(fpm))) fpm"
    }
}
