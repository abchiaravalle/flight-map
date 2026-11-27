import Foundation

/// Every network call the app makes. No accounts, no keys, no trackers: each call goes straight from the device to
/// a public service. The User-Agent names the app and its public repo so the services know who is calling.
public actor FeedClient {
    public static let userAgent = "FlightMap/0.1 (open source; github.com/abchiaravalle/flight-map)"

    public struct HTTPError: Error, LocalizedError {
        public var status: Int
        public var retryAfter: TimeInterval?
        public var errorDescription: String? {
            switch status {
            case 429: return "Busy right now. Trying again shortly."
            case 403: return "This network refused the request."
            default: return "The server answered \(status)."
            }
        }
    }

    public struct Response: Sendable {
        public var data: Data
        public var status: Int
        public var headers: [String: String]
    }

    private let session: URLSession
    /// Tests point every host at a local stand-in.
    public let overrideBase: URL?

    public init(overrideBase: URL? = nil) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.httpAdditionalHeaders = ["User-Agent": Self.userAgent, "Accept": "application/json"]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: cfg)
        self.overrideBase = overrideBase
    }

    // MARK: endpoints

    public static func url(for req: FeedPlanner.Request) -> URL {
        switch req {
        case .cell(let c, .adsblol):
            return URL(string: String(format: "https://api.adsb.lol/v2/point/%.4f/%.4f/%d", c.center.lat, c.center.lon, Int(c.radiusNM)))!
        case .cell(let c, _):
            return URL(string: String(format: "https://opendata.adsb.fi/api/v3/lat/%.4f/lon/%.4f/dist/%d", c.center.lat, c.center.lon, Int(c.radiusNM)))!
        case .box(let b):
            // OpenSky can't take an antimeridian-crossing box; send the wider half (rare, ocean only).
            var w = b.west, e = b.east
            if b.crossesAntimeridian { if 180 - w > e + 180 { e = 180 } else { w = -180 } }
            return URL(string: String(format: "https://opensky-network.org/api/states/all?lamin=%.3f&lomin=%.3f&lamax=%.3f&lomax=%.3f&extended=1",
                                      b.south, w, b.north, e))!
        }
    }

    public static func searchURL(_ intent: SearchIntent) -> URL? {
        let base = "https://opendata.adsb.fi/api/v2"
        switch intent {
        case .callsign(let s): return URL(string: "\(base)/callsign/\(s)")
        case .registration(let s): return URL(string: "\(base)/registration/\(s)")
        case .hex(let s): return URL(string: "\(base)/hex/\(s)")
        case .squawk(let s): return URL(string: "\(base)/sqk/\(s)")
        case .text: return nil
        }
    }

    public static func routeURL(_ callsign: String) -> URL { URL(string: "https://api.adsbdb.com/v0/callsign/\(callsign)")! }
    public static func photoURL(_ hex: String) -> URL { URL(string: "https://api.planespotters.net/pub/photos/hex/\(hex)")! }
    public static func trackURL(_ hex: String) -> URL { URL(string: "https://opensky-network.org/api/tracks/all?icao24=\(hex)&time=0")! }
    public static func metarURL(_ icao: String) -> URL { URL(string: "https://aviationweather.gov/api/data/metar?ids=\(icao)&format=json")! }
    public static let militaryURL = URL(string: "https://opendata.adsb.fi/api/v2/mil")!

    // MARK: transport

    public func get(_ url: URL) async throws -> Response {
        var u = url
        if let base = overrideBase, var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) {
            // http://127.0.0.1:port/<host>/<path>?<query>
            comps.path = "/" + (url.host ?? "") + url.path
            comps.query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.query
            u = comps.url ?? url
        }
        let (data, resp) = try await session.data(from: u)
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        var headers: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { headers[String(describing: k).lowercased()] = String(describing: v) }
        guard (200..<300).contains(status) || status == 404 else {
            throw HTTPError(status: status, retryAfter: headers["retry-after"].flatMap(TimeInterval.init))
        }
        return Response(data: data, status: status, headers: headers)
    }
}
