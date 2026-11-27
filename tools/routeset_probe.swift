import Foundation

// routeset_probe <flights.json>: ask adsb.lol's public route service (POST /api/0/routeset, free, no key) for every
// sampled flight in one call, and print what it says next to adsbdb's answer. Uses URLSession (same as the app).
let path = CommandLine.arguments[1]
let flights = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [[String: Any]]
let planes = flights.map { ["callsign": $0["callsign"]!, "lat": $0["lat"]!, "lng": $0["lon"]!] }
var req = URLRequest(url: URL(string: "https://api.adsb.lol/api/0/routeset")!)
req.httpMethod = "POST"
req.setValue("application/json", forHTTPHeaderField: "Content-Type")
req.setValue("FlightMap/0.4 (+https://github.com/abchiaravalle/flight-map)", forHTTPHeaderField: "User-Agent")
req.httpBody = try! JSONSerialization.data(withJSONObject: ["planes": planes])
let sem = DispatchSemaphore(value: 0)
URLSession.shared.dataTask(with: req) { data, resp, err in
    let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
    print("HTTP \(status) \(data?.count ?? 0) bytes \(err?.localizedDescription ?? "")")
    if let data { try? data.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".json", with: "_routeset.json"))) }
    if let h = resp as? HTTPURLResponse { for (k, v) in h.allHeaderFields where "\(k)".lowercased().contains("rate") || "\(k)".lowercased().contains("quota") { print(k, v) } }
    sem.signal()
}.resume()
sem.wait()
