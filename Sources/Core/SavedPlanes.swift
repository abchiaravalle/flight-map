import Foundation

/// A plane the user saved by its tail number: one they flew on, or one they follow.
public struct SavedPlane: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case flownOn, following
        public var label: String { self == .flownOn ? "I flew on it" : "Following" }
    }

    public var id: String { registration }
    public var registration: String        // "N526DN" (always uppercase, the identity)
    public var hex: String?                // transponder code once known ("a69f90")
    public var kind: Kind
    public var note: String                // "Honeymoon, ATL to LHR"
    public var flownOn: Date?              // when they flew on it (optional)
    public var notify: Bool                // alert when it takes off / lands
    public var added: Date
    // What we learned the last time it was seen (so the list says something useful when it isn't flying).
    public var typeCode: String?
    public var typeName: String?
    public var owner: String?
    public var lastSeen: Date?
    public var lastCallsign: String?
    public var lastLat: Double?
    public var lastLon: Double?
    public var lastOnGround: Bool?

    public init(registration: String, hex: String? = nil, kind: Kind = .following, note: String = "",
                flownOn: Date? = nil, notify: Bool = false, added: Date = Date()) {
        self.registration = SavedPlane.normalize(registration)
        self.hex = hex?.lowercased()
        self.kind = kind; self.note = note; self.flownOn = flownOn; self.notify = notify; self.added = added
    }

    /// "n 526-dn " -> "N526DN"; keeps the dash where registrations use one ("g-xlea" -> "G-XLEA").
    public static func normalize(_ s: String) -> String {
        let t = s.uppercased().filter { !$0.isWhitespace }
        return t
    }

    /// Fill in what we know from a live sighting.
    public mutating func learn(from a: Aircraft) {
        hex = a.hex
        if let t = a.typeCode { typeCode = t }
        if let t = a.typeName { typeName = t }
        if let o = a.owner { owner = o }
        lastSeen = a.positionTime
        lastCallsign = a.callsign ?? lastCallsign
        lastLat = a.lat; lastLon = a.lon
        lastOnGround = a.onGround
    }
}

/// Where a saved plane is right now.
public enum SavedStatus: Equatable, Sendable {
    case flying(Aircraft)
    case onGround(Aircraft)
    case notTracked             // not heard from any receiver right now
    case unknownCode            // we don't know its transponder code yet (and it isn't flying under its registration)

    public var isLive: Bool { if case .flying = self { return true }; if case .onGround = self { return true }; return false }
}

/// Take-off / landing events between two checks, for planes with alerts on.
public enum WatchEvents {
    public enum State: String, Codable, Sendable { case airborne, ground, gone }
    public struct Event: Equatable, Sendable {
        public var registration: String
        public var kind: Kind
        public enum Kind: String, Sendable { case tookOff, landed }
    }

    public static func state(_ a: Aircraft?) -> State {
        guard let a else { return .gone }
        return a.onGround ? .ground : .airborne
    }

    /// `previous` is the last stored state per registration (nil = never checked: no event, just record it).
    /// Gone -> airborne counts as a take-off (receivers often miss the ground roll); airborne -> gone is NOT a
    /// landing (it may just have flown out of coverage).
    public static func events(previous: [String: State], current: [String: State], alertsOn: Set<String>) -> [Event] {
        var out: [Event] = []
        for (reg, now) in current where alertsOn.contains(reg) {
            guard let before = previous[reg], before != now else { continue }
            if now == .airborne && (before == .ground || before == .gone) { out.append(Event(registration: reg, kind: .tookOff)) }
            if now == .ground && before == .airborne { out.append(Event(registration: reg, kind: .landed)) }
        }
        return out.sorted { $0.registration < $1.registration }
    }
}

/// US registrations map to transponder codes by a fixed FAA rule (N1 = a00001 ... N99999 = adf7c7), so a US tail
/// number can be followed even before any receiver has seen it.
public enum NNumber {
    static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")   // no I or O
    static let suffixSize = 1 + 24 * 25                        // "", A, AA..AZ, B, ... = 601
    static let bucketSizes = [10111, 951, 35]                  // after the 1st, 2nd, 3rd digit

    public static func icao(_ registration: String) -> String? {
        let s = Array(SavedPlane.normalize(registration).replacingOccurrences(of: "-", with: ""))
        guard s.count >= 2, s.count <= 6, s[0] == "N", let d1 = s[1].wholeNumberValue, d1 >= 1 else { return nil }
        var off = 1 + (d1 - 1) * 101711
        var level = 0          // digits after the first so far
        var i = 2
        while i < s.count {
            let c = s[i]
            if let d = c.wholeNumberValue {
                if level < 3 {
                    off += suffixSize + d * bucketSizes[level]
                    level += 1
                } else {
                    guard i == s.count - 1 else { return nil }   // 5th digit must be last
                    off += 1 + 24 + d
                }
                i += 1
            } else {
                guard let li = letters.firstIndex(of: c) else { return nil }
                let rest = s.count - i
                if level == 3 {
                    guard rest == 1 else { return nil }          // only one letter fits after 4 digits
                    off += 1 + li
                } else {
                    guard rest <= 2 else { return nil }
                    off += 1 + li * 25
                    if rest == 2 {
                        guard let lj = letters.firstIndex(of: s[i + 1]) else { return nil }
                        off += 1 + lj
                    }
                }
                break
            }
        }
        return String(format: "%06x", 0xa00000 + off)
    }
}
