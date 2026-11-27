import Foundation

// resolve_cli <flights.json> <traces_dir>: for every sampled flight with a saved path, run the app's real
// RouteResolver and print what the card would show. Build with Sources/Core/{Geo,Aircraft,Decoders,Catalog}.swift.
let flights = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [[String: Any]]
let dir = CommandLine.arguments[2]
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let cat = Catalog(airportsJSON: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])),
                  airlinesJSON: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4])))
var counts: [String: Int] = [:]
for f in flights {
    let hex = f["hex"] as! String, cs = f["callsign"] as! String
    guard let td = try? Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(hex).json")) else { continue }
    let track = DetailDecoder.trace(td)
    var route: FlightRoute?
    if let r = f["route"] as? [String: Any], let o = r["origin"] as? [String: Any], let d = r["destination"] as? [String: Any] {
        route = FlightRoute(callsign: cs, iataFlight: nil, airlineName: nil, airlineICAO: nil,
                            origin: cat.airport(code: o["icao"] as! String), destination: cat.airport(code: d["icao"] as! String))
    }
    let p = Geo.Point(lat: f["lat"] as! Double, lon: f["lon"] as! Double)
    let t = RouteResolver.takeoff(from: track, airports: cat.airports)
    let res = RouteResolver.resolve(route: route, takeoff: t, pathChecked: true, plane: p,
                                    trackDeg: (f["track"] as! NSNumber).doubleValue, onGround: false)
    let listed = route.map { "\($0.origin?.code ?? "?")-\($0.destination?.code ?? "?")" } ?? "none"
    let shown: String
    switch res {
    case .confirmed(let o, let d)?: shown = "ROUTE \(o.code) to \(d.code) (confirmed by take-off)"; counts["route, confirmed", default: 0] += 1
    case .plausible(let o, let d)?: shown = "ROUTE \(o.code) to \(d.code) (no take-off seen, fits)"; counts["route, fits", default: 0] += 1
    case .originOnly(let o, _)?: shown = "FROM \(o.code) (destination unknown)"; counts["from airport only", default: 0] += 1
    case .unknown?, nil: shown = "nothing"; counts["nothing", default: 0] += 1
    }
    print("\(cs.padding(toLength: 8, withPad: " ", startingAt: 0)) listed \(listed.padding(toLength: 8, withPad: " ", startingAt: 0)) took off \(t?.airport.code ?? "not seen")  ->  \(shown)")
}
print(counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "))
