import Foundation
import CoreLocation

/// Where a position came from. ADS-B is the plane broadcasting its own GPS position; MLAT is worked out by
/// timing one signal at several receivers (older planes); TIS-B/ADS-R is relayed by the FAA ground stations.
public enum PositionSource: String, Codable, Sendable {
    case adsb, mlat, tisb, adsr, modeS, other

    public init(readsbType: String?) {
        switch readsbType ?? "" {
        case let t where t.hasPrefix("adsb"): self = .adsb
        case "mlat": self = .mlat
        case let t where t.hasPrefix("tisb"): self = .tisb
        case let t where t.hasPrefix("adsr"): self = .adsr
        case "mode_s": self = .modeS
        default: self = .other
        }
    }

    public var label: String {
        switch self {
        case .adsb: return "ADS-B"
        case .mlat: return "MLAT"
        case .tisb: return "TIS-B"
        case .adsr: return "ADS-R"
        case .modeS: return "Mode S"
        case .other: return "Other"
        }
    }
}

/// Which public network answered.
public enum FeedSource: String, Codable, Sendable, CaseIterable {
    case adsbfi, adsblol, opensky, sample

    public var name: String {
        switch self {
        case .adsbfi: return "adsb.fi"
        case .adsblol: return "adsb.lol"
        case .opensky: return "OpenSky Network"
        case .sample: return "Sample data"
        }
    }
}

/// The silhouette drawn on the map.
public enum PlaneKind: String, Sendable, CaseIterable {
    case jet, heavy, turboprop, light, helicopter, glider, balloon, drone, ground, unknown
}

public struct Aircraft: Identifiable, Equatable, Sendable {
    public var id: String { hex }
    public var hex: String                 // 24-bit ICAO address, lowercase ("~" prefix = non-ICAO/TIS-B)
    public var callsign: String?           // "DAL500"
    public var registration: String?       // "N526DN"
    public var typeCode: String?           // "A359"
    public var typeName: String?           // "AIRBUS A-350-900"
    public var owner: String?              // "DELTA AIR LINES INC"
    public var year: String?
    public var category: String?           // emitter category "A3"
    public var lat: Double
    public var lon: Double
    public var altitudeFt: Int?            // barometric; nil when unknown
    public var geoAltitudeFt: Int?
    public var onGround: Bool
    public var groundSpeedKt: Double?
    public var trackDeg: Double?
    public var verticalRateFpm: Int?
    public var squawk: String?
    public var emergency: String?          // readsb "general", "lifeguard", "nordo", "unlawful", ...
    public var military: Bool
    public var positionSource: PositionSource
    public var feed: FeedSource
    /// Local time the position was measured (fetch time minus the age the server reported).
    public var positionTime: Date
    public var rssi: Double?
    public var messages: Int?

    public init(hex: String, callsign: String? = nil, registration: String? = nil, typeCode: String? = nil,
                typeName: String? = nil, owner: String? = nil, year: String? = nil, category: String? = nil,
                lat: Double, lon: Double, altitudeFt: Int? = nil, geoAltitudeFt: Int? = nil, onGround: Bool = false,
                groundSpeedKt: Double? = nil, trackDeg: Double? = nil, verticalRateFpm: Int? = nil,
                squawk: String? = nil, emergency: String? = nil, military: Bool = false,
                positionSource: PositionSource = .adsb, feed: FeedSource = .adsbfi, positionTime: Date = Date(),
                rssi: Double? = nil, messages: Int? = nil) {
        self.hex = hex; self.callsign = callsign; self.registration = registration; self.typeCode = typeCode
        self.typeName = typeName; self.owner = owner; self.year = year; self.category = category
        self.lat = lat; self.lon = lon; self.altitudeFt = altitudeFt; self.geoAltitudeFt = geoAltitudeFt
        self.onGround = onGround; self.groundSpeedKt = groundSpeedKt; self.trackDeg = trackDeg
        self.verticalRateFpm = verticalRateFpm; self.squawk = squawk; self.emergency = emergency
        self.military = military; self.positionSource = positionSource; self.feed = feed
        self.positionTime = positionTime; self.rssi = rssi; self.messages = messages
    }

    public var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    /// Best label for lists: callsign, else registration, else hex.
    public var title: String { callsign ?? registration ?? hex.uppercased() }

    /// 7500 hijack, 7600 radio failure, 7700 general emergency (or readsb's own emergency flag).
    public var emergencyKind: EmergencyKind? {
        switch squawk {
        case "7500": return .hijack
        case "7600": return .radio
        case "7700": return .general
        default: break
        }
        switch emergency {
        case nil, "none", "": return nil
        case "unlawful": return .hijack
        case "nordo": return .radio
        default: return .general
        }
    }

    public var kind: PlaneKind { PlaneKind.classify(category: category, typeCode: typeCode, onGround: onGround) }

    /// Fold a fresher report into this one, keeping details the new source didn't send
    /// (OpenSky has no registration or type; adsb.lol has no type name).
    public func merged(with newer: Aircraft) -> Aircraft {
        var m = newer
        m.callsign = newer.callsign ?? callsign
        m.registration = newer.registration ?? registration
        m.typeCode = newer.typeCode ?? typeCode
        m.typeName = newer.typeName ?? typeName
        m.owner = newer.owner ?? owner
        m.year = newer.year ?? year
        m.category = newer.category ?? category
        m.altitudeFt = newer.altitudeFt ?? (newer.onGround ? nil : altitudeFt)
        m.trackDeg = newer.trackDeg ?? trackDeg
        m.military = newer.military || military
        return m
    }
}

public enum EmergencyKind: String, Sendable {
    case general, radio, hijack
    public var label: String {
        switch self {
        case .general: return "Emergency (7700)"
        case .radio: return "Radio failure (7600)"
        case .hijack: return "Unlawful interference (7500)"
        }
    }
}

extension PlaneKind {
    /// ICAO type designators that are propeller aircraft even though they report category A2/A3.
    static let turboprops: Set<String> = [
        "AT43", "AT44", "AT45", "AT46", "AT72", "AT73", "AT75", "AT76", "DH8A", "DH8B", "DH8C", "DH8D", "SF34",
        "SB20", "JS31", "JS32", "JS41", "B190", "B350", "BE20", "BE9L", "BE99", "C208", "C212", "D228", "D328",
        "E120", "F27", "F50", "PC12", "PC24", "SW4", "L410", "AN24", "AN26", "AN28", "AN32", "C130", "C30J",
        "P3", "E2", "CN35", "C295", "Q400", "DHC6", "DHC7", "MA60", "Y12", "BE30", "BE40", "PAY1", "PAY2",
        "PAY3", "PAY4", "P180", "TBM7", "TBM8", "TBM9", "KODI", "C441", "C425", "C406", "SC7", "AN12", "AN22",
        "A400", "P8"
    ]
    static let heavies: Set<String> = [
        "A332", "A333", "A337", "A338", "A339", "A342", "A343", "A345", "A346", "A359", "A35K", "A388", "A3ST",
        "B741", "B742", "B743", "B744", "B748", "B74S", "B762", "B763", "B764", "B772", "B773", "B77L", "B77W",
        "B778", "B779", "B788", "B789", "B78X", "MD11", "DC10", "IL96", "IL76", "A124", "A225", "C5M", "C17",
        "KC10", "K35R", "E3TF", "B52", "A306", "A30B", "A310", "L101", "BLCF", "BSCA"
    ]
    static let helicopterPrefixes = ["EC", "H1", "H2", "H5", "H6", "R22", "R44", "R66", "B06", "B407", "B412",
                                     "B429", "B505", "S76", "S92", "AS3", "AS5", "A109", "A119", "A139", "A169",
                                     "A189", "UH1", "H60", "H47", "MI8", "BK17", "EXPL", "AS65", "CH47", "V22"]

    public static func classify(category: String?, typeCode: String?, onGround: Bool) -> PlaneKind {
        let t = (typeCode ?? "").uppercased()
        if !t.isEmpty {
            if heavies.contains(t) { return .heavy }
            if turboprops.contains(t) { return .turboprop }
            if helicopterPrefixes.contains(where: { t.hasPrefix($0) }) && category != "A3" && category != "A5" {
                return .helicopter
            }
        }
        switch category ?? "" {
        case "A1": return .light
        case "A2": return .jet
        case "A3", "A4", "A6": return .jet
        case "A5": return .heavy
        case "A7": return .helicopter
        case "B1", "B4": return .glider
        case "B2": return .balloon
        case "B6": return .drone
        case "C1", "C2", "C3", "C4", "C5": return .ground
        default:
            if t.hasPrefix("C1") || t.hasPrefix("P28") || t.hasPrefix("SR2") || t.hasPrefix("DA4") || t.hasPrefix("BE3") {
                return .light
            }
            return t.isEmpty ? .unknown : .jet
        }
    }
}
