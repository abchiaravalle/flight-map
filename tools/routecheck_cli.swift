import Foundation

// routecheck_cli <flights.json>: runs the app's real RouteCheck (Sources/Core/Geo.swift) on each sampled flight and
// prints why each one passes or fails. Build: swiftc -O Sources/Core/Geo.swift tools/routecheck_cli.swift -o /tmp/routecheck
let path = CommandLine.arguments[1]
let flights = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [[String: Any]]
var shown = 0, hidden = 0
var out: [[String: Any]] = []
for f in flights {
    guard let r = f["route"] as? [String: Any], let o = r["origin"] as? [String: Any], let d = r["destination"] as? [String: Any] else { continue }
    let p = Geo.Point(lat: f["lat"] as! Double, lon: f["lon"] as! Double)
    let op = Geo.Point(lat: (o["lat"] as! NSNumber).doubleValue, lon: (o["lon"] as! NSNumber).doubleValue)
    let dp = Geo.Point(lat: (d["lat"] as! NSNumber).doubleValue, lon: (d["lon"] as! NSNumber).doubleValue)
    let trk = (f["track"] as! NSNumber).doubleValue
    let ok = RouteCheck.fits(plane: p, trackDeg: trk, onGround: false, origin: op, destination: dp)
    let total = Geo.distanceNM(op, dp)
    let off = Geo.trackOffsets(of: p, from: op, to: dp)
    let want = Geo.bearing(p, dp)
    let turn = abs(((trk - want) + 540).truncatingRemainder(dividingBy: 360) - 180)
    if ok { shown += 1 } else { hidden += 1 }
    out.append(["callsign": f["callsign"]!, "area": f["area"]!, "route": "\(o["iata"]!)-\(d["iata"]!)", "shown": ok,
                "routeNM": Int(total), "offLineNM": Int(off.cross.rounded()), "alongNM": Int(off.along.rounded()),
                "headingOffDeg": Int(turn), "toDestNM": Int(Geo.distanceNM(p, dp)), "fromOriginNM": Int(Geo.distanceNM(p, op))])
}
print("shown \(shown), hidden \(hidden)")
let data = try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
try! data.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".json", with: "_check.json")))
