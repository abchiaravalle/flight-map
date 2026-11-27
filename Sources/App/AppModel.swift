import Foundation
import QuartzCore
import SwiftUI
import CoreLocation
import Observation
import MapKit

enum MapLook: String, Codable, CaseIterable, Identifiable {
    case dark, light, satellite, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .satellite: return "Satellite"
        case .system: return "Match system"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var units = Units()
    var look: MapLook = .dark
    var showLabels = true
    var showRadar = false
    var showAirports = true
    var showTrail = true
    var filter = FlightFilter()

    static let key = "settings.v1"
    static func load() -> AppSettings {
        guard let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: d) else { return AppSettings() }
        return s
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
}

/// Details for the selected plane, loaded on demand and cached.
struct FlightDetails: Equatable {
    var route: FlightRoute?
    var routeChecked = false
    var routeLooksWrong = false
    /// What the card and map actually show (routes checked against where this flight took off).
    var resolved: RouteResolver.Result?
    var liveChecked = false
    var photo: AircraftPhoto?
    var photoChecked = false
    var track: [TrackPoint] = []
    var trackChecked = false
}

struct SearchResults: Equatable {
    var live: [Aircraft] = []          // planes already on the map
    var worldwide: [Aircraft] = []     // from a worldwide lookup
    var airports: [Airport] = []
    var airlines: [Catalog.Airline] = []
    var lookingUp = false
    var isEmpty: Bool { live.isEmpty && worldwide.isEmpty && airports.isEmpty && airlines.isEmpty }
}

/// Status line under the search bar.
struct FeedStatus: Equatable {
    var lastUpdate: Date?
    var activeFeed: FeedSource?
    var problem: String?
    var partial = false               // zoomed out further than live circles cover
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    // Data
    private(set) var store = FlightStore()
    @ObservationIgnored private(set) var planner = FeedPlanner()
    @ObservationIgnored let client: FeedClient
    let catalog = Catalog.bundled()
    @ObservationIgnored var corrections: [String: Motion.Correction] = [:]
    /// Positions we've seen this session per plane (extends the published path, or stands in when there is none).
    @ObservationIgnored private(set) var breadcrumbs: [String: [TrackPoint]] = [:]

    // Saved planes (by tail number), stored on the device only
    var saved: [SavedPlane] = SavedStore.load() { didSet { if saved != oldValue { SavedStore.save(saved) } } }
    var savedStatus: [String: SavedStatus] = [:]
    var savedCheckedAt: Date?
    var showingSaved = false
    var editingSaved: SavedPlane?
    @ObservationIgnored private var savedLoop: Task<Void, Never>?
    @ObservationIgnored private var lastWatch: [String: WatchEvents.State] = SavedStore.loadWatch()

    // View state
    var settings = AppSettings.load() { didSet { if settings != oldValue { settings.save(); filterVersion += 1 } } }
    /// Where the map is looking. Not observed: the map changes it every frame of a pan, and SwiftUI views that read
    /// it would rebuild 60 times a second. Views that need it read it on their own timer.
    @ObservationIgnored var visibleBox = GeoBox(center: Geo.Point(lat: 39, lon: -96), latSpan: 30, lonSpan: 50)
    var selectedHex: String? { didSet { if selectedHex != oldValue { selectionChanged() } } }
    var selectedAirport: Airport?
    var details: [String: FlightDetails] = [:]
    var weather: [String: AirportWeather] = [:]
    var status = FeedStatus()
    var following = false
    var searchText = "" { didSet { if searchText != oldValue { searchChanged() } } }
    var search = SearchResults()
    var showingFilters = false
    var showingSettings = false
    var showingOverhead = false
    var showingSearch = false
    /// The map listens to these.
    var centerRequest: CenterRequest?
    var filterVersion = 0
    var userLocation: CLLocationCoordinate2D?

    struct CenterRequest: Equatable {
        var id = UUID()
        var center: CLLocationCoordinate2D
        var spanDeg: Double?
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    // Modes
    let sampleMode: Bool
    let uiTest: Bool
    @ObservationIgnored let debugLog = UserDefaults.standard.bool(forKey: "fmLog")
    let lagTest = UserDefaults.standard.bool(forKey: "lagTest")
    static let lagMarker = Geo.Point(lat: 36.0, lon: -89.0)
    static let lagMarkerHex = "c1a900"
    /// Bumps whenever the plane list changes (the map layer redraws only when needed).
    @ObservationIgnored private(set) var storeVersion = 0
    /// Bumps when a selected plane's route or path arrives (the map draws the lines at once, not on its 2 s timer).
    @ObservationIgnored private(set) var routeVersion = 0
    /// How much of the visible area has been loaded (for the status pill while a big view fills).
    var fill: (done: Int, total: Int) = (0, 0)
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored var requestLog: [FeedSource: Int] = [:]
    @ObservationIgnored var errorLog: [String] = []
    @ObservationIgnored private var cellPayload: [String: Int] = [:]

    init() {
        let d = UserDefaults.standard
        if d.bool(forKey: "fmLog") { setvbuf(stdout, nil, _IOLBF, 0) }   // test log lines reach the file immediately
        sampleMode = d.bool(forKey: "sample")
        uiTest = d.bool(forKey: "uiTest")
        let base = d.string(forKey: "feedBase").flatMap(URL.init(string:))
        client = FeedClient(overrideBase: base)
        if sampleMode {
            settings = AppSettings()
            if lagTest { settings.showLabels = false; settings.showAirports = false }
            SavedStore.disabled = true          // sample/test runs never touch the real saved list
            saved = []
        }
        visibleBox = Self.startingView(sample: sampleMode)
        if let saved = d.string(forKey: "lastView"), !sampleMode, d.string(forKey: "view") == nil {
            let p = saved.split(separator: ",").compactMap { Double($0) }
            if p.count == 3 { visibleBox = GeoBox(center: Geo.Point(lat: p[0], lon: p[1]), latSpan: min(p[2], 12), lonSpan: min(p[2], 12)) }
        }
    }

    /// First view: `-view lat,lon,span` (tests), the sample area, or a guess from the phone's region
    /// (the whole lower 48 in the US, the country's busiest airport elsewhere). Location is only asked on tap.
    static func startingView(sample: Bool) -> GeoBox {
        if let v = UserDefaults.standard.string(forKey: "view") {
            let p = v.split(separator: ",").compactMap { Double($0) }
            if p.count == 3 { return GeoBox(center: Geo.Point(lat: p[0], lon: p[1]), latSpan: p[2], lonSpan: p[2]) }
        }
        if UserDefaults.standard.bool(forKey: "lagTest") { return GeoBox(center: lagMarker, latSpan: 2.5, lonSpan: 2.5) }
        if sample { return GeoBox(center: Geo.Point(lat: 34.0, lon: -84.4), latSpan: 3.2, lonSpan: 3.2) }
        // A regional view loads in a few seconds (the whole country takes ~40 requests at 1 per second).
        let zones: [String: (Double, Double)] = [
            "America/New_York": (36.5, -81), "America/Detroit": (41.5, -84), "America/Chicago": (36.5, -92),
            "America/Denver": (39.5, -105), "America/Phoenix": (33.5, -112), "America/Los_Angeles": (36, -119.5),
            "America/Anchorage": (61.2, -150), "Pacific/Honolulu": (21.0, -157.5), "America/Toronto": (43.7, -79.6),
            "America/Vancouver": (49.2, -123), "Europe/London": (51.5, -1), "Europe/Paris": (48.9, 2.4),
            "Europe/Berlin": (50.5, 9), "Asia/Tokyo": (35.6, 139.8), "Australia/Sydney": (-33.9, 151.2)]
        if let z = zones[TimeZone.current.identifier] {
            return GeoBox(center: Geo.Point(lat: z.0, lon: z.1), latSpan: 7, lonSpan: 7)
        }
        let region = Locale.current.region?.identifier ?? "US"
        if region == "US" { return GeoBox(center: Geo.Point(lat: 36.5, lon: -88), latSpan: 9, lonSpan: 9) }
        let cat = Catalog.bundled()
        if let a = cat.airports.filter({ $0.country == region && $0.isMajor }).max(by: { $0.longestRunwayFt < $1.longestRunwayFt }) {
            return GeoBox(center: Geo.Point(lat: a.lat, lon: a.lon), latSpan: 6, lonSpan: 6)
        }
        return GeoBox(center: Geo.Point(lat: 48, lon: 8), latSpan: 20, lonSpan: 20)
    }

    var selected: Aircraft? { selectedHex.flatMap { store.aircraft[$0] } }
    var selectedDetails: FlightDetails? { selectedHex.flatMap { details[$0] } }

    var visibleCount: Int {
        let b = visibleBox
        return store.aircraft.values.reduce(0) { $0 + (b.contains(Geo.Point(lat: $1.lat, lon: $1.lon)) && settings.filter.allows($1) ? 1 : 0) }
    }

    // MARK: lifecycle

    func start() {
        guard loop == nil else { return }
        if sampleMode { loadSample(); return }
        if uiTest { Task { try? await Task.sleep(for: .seconds(6)); applyTestLaunchArgs() } }
        startSavedLoop()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil; savedLoop?.cancel(); savedLoop = nil }

    /// Called when a pan/zoom ENDS (not every frame).
    func viewChanged(_ box: GeoBox) {
        visibleBox = box
        prefetchRoutes()
        if !sampleMode {
            UserDefaults.standard.set(String(format: "%.4f,%.4f,%.3f", box.center.lat, box.center.lon, max(box.latSpan, 0.05)), forKey: "lastView")
        }
    }

    // MARK: fetching

    private func tick() async {
        let now = Date()
        let box = visibleBox.padded(0.08)
        let (cells, complete) = Coverage.cells(for: box, limit: 40)
        status.partial = !complete
        planner.prune(now: now)
        // Refresh cells less often when their replies are big (keeps phone data use reasonable).
        let ready = cells.filter { c in
            let kb = Double(cellPayload[c.key] ?? 0) / 1024
            let minGap = 2.5 + min(6, kb / 60)
            return now.timeIntervalSince(planner.lastFetched[c.key] ?? .distantPast) >= minGap
        }
        let done = cells.filter { planner.lastFetched[$0.key] != nil }.count
        if fill.done != done || fill.total != cells.count { fill = (done, cells.count) }
        planner.resetBurstIfFilled(cells: cells)
        guard let req = planner.next(cells: ready, now: now) else {
            store.prune(now: now)
            return
        }
        planner.willSend(req, now: now)
        guard case .cell(let cell, let feed) = req else { return }
        requestLog[feed, default: 0] += 1
        if debugLog { print(String(format: "FMLOG %.3f REQ %@ %@ cells=%d", now.timeIntervalSince1970, feed.rawValue, cell.key, cells.count)) }
        do {
            let resp = try await client.get(FeedClient.url(for: req))
            let fetched = Date()
            if feed == .adsblol, let r = resp.headers["x-ratelimit-remaining"].flatMap({ Int($0.split(separator: ",").first ?? "") }) {
                planner.lolRemaining = r
            }
            let td = CACurrentMediaTime()
            let data = resp.data
            // JSON parsing happens off the main thread so the map never waits on it.
            let result = try await Task.detached(priority: .userInitiated) {
                try FeedDecoder.readsb(data, feed: feed, fetchedAt: fetched)
            }.value
            Perf.shared.decodeMs += (CACurrentMediaTime() - td) * 1000
            planner.succeeded(feed)
            cellPayload[cell.key] = resp.data.count
            if debugLog { print(String(format: "FMLOG %.3f OK %@ planes=%d bytes=%d store=%d", fetched.timeIntervalSince1970, feed.rawValue, result.aircraft.count, resp.data.count, store.count)) }
            apply(result.aircraft, coverage: .circle(cell), at: fetched)
            if status.lastUpdate == nil { prefetchRoutes() }
            status.lastUpdate = fetched
            status.activeFeed = feed
            status.problem = nil
        } catch {
            let http = error as? FeedClient.HTTPError
            planner.failed(feed, status: http?.status, retryAfter: http?.retryAfter, now: Date())
            if debugLog { print("FMLOG \(Date().timeIntervalSince1970) FAIL \(feed.rawValue) \(http?.status ?? -1) \(error.localizedDescription)") }
            errorLog.append("\(Date()) \(feed.name): \(error.localizedDescription)")
            if errorLog.count > 50 { errorLog.removeFirst(errorLog.count - 50) }
            if status.lastUpdate.map({ Date().timeIntervalSince($0) > 15 }) ?? true {
                status.problem = (error as? URLError)?.code == .notConnectedToInternet
                    ? "You're offline." : "\(feed.name) isn't answering. Trying the backup."
            }
        }
    }

    private func apply(_ batch: [Aircraft], coverage: FlightStore.Coverage?, at t: Date) {
        let ta = CACurrentMediaTime()
        defer { Perf.shared.applyMs += (CACurrentMediaTime() - ta) * 1000 }
        // Remember where each plane is drawn right now, so a fresh fix glides in instead of jumping.
        var shown: [String: Geo.Point] = [:]
        for a in batch { if let old = store.aircraft[a.hex] { shown[a.hex] = displayPosition(old, at: t) } }
        let r = store.merge(batch, coverage: coverage, now: t)
        storeVersion &+= 1
        for hex in r.moved {
            guard let new = store.aircraft[hex], let was = shown[hex] else { continue }
            corrections[hex] = Motion.Correction.between(shown: was, newPrediction: Motion.predicted(new, at: t), at: t)
            var crumbs = breadcrumbs[hex] ?? []
            if crumbs.last.map({ new.positionTime.timeIntervalSince($0.time) > 8 }) ?? true {
                crumbs.append(TrackPoint(time: new.positionTime, lat: new.lat, lon: new.lon, altitudeFt: new.altitudeFt, onGround: new.onGround))
                if crumbs.count > 900 { crumbs.removeFirst(crumbs.count - 900) }
                breadcrumbs[hex] = crumbs
            }
        }
        store.keepOnly(near: visibleBox, now: t, pinned: selectedHex)
        if corrections.count > store.count * 2 + 50 { corrections = corrections.filter { store.aircraft[$0.key] != nil } }
        if breadcrumbs.count > 3000 { breadcrumbs = breadcrumbs.filter { store.aircraft[$0.key] != nil } }
        if following, let s = selected { centerRequest = CenterRequest(center: Motion.predicted(s, at: t).coordinate, spanDeg: nil) }
    }

    /// Where to draw a plane at time t (dead reckoning + glide correction).
    func displayPosition(_ a: Aircraft, at t: Date) -> Geo.Point {
        let p = Motion.predicted(a, at: t)
        return corrections[a.hex]?.apply(to: p, at: t) ?? p
    }

    // MARK: selection + details

    func select(_ hex: String?, center: Bool = false) {
        selectedAirport = nil
        selectedHex = hex
        if center, let a = selected { centerRequest = CenterRequest(center: a.coordinate, spanDeg: nil) }
    }

    func selectAirport(_ a: Airport?) {
        selectedHex = nil
        selectedAirport = a
        if let a { loadWeather(a) }
    }

    @ObservationIgnored var tapTime: [String: CFTimeInterval] = [:]
    @ObservationIgnored private var tapDelayed = false
    func timing(_ hex: String, _ what: String) {
        guard debugLog, let t = tapTime[hex] else { return }
        print(String(format: "FMTAP %@ %@ +%.0f ms", hex, what, (CACurrentMediaTime() - t) * 1000))
    }

    private func selectionChanged() {
        following = false
        guard let hex = selectedHex, let a = store.aircraft[hex] else { return }
        tapTime[hex] = CACurrentMediaTime()
        if details[hex] == nil { details[hex] = FlightDetails() }
        startReresolving(hex)
        if sampleMode { loadSampleDetails(hex); return }
        let cs = a.callsign
        Task(priority: .userInitiated) { await loadRoute(hex: hex, callsign: cs); timing(hex, "route \(details[hex]?.route != nil ? "found" : "none") wrong=\(details[hex]?.routeLooksWrong ?? false)") }
        Task { await loadPhoto(hex: hex, registration: a.registration); timing(hex, "photo") }
        Task(priority: .userInitiated) {
            await ensureLiveRoutes()
            details[hex]?.liveChecked = true
            resolveRoute(hex: hex)
            timing(hex, "live routes")
        }
        Task { await loadTrack(hex: hex); timing(hex, "track \(details[hex]?.track.count ?? 0) pts") }
    }

    /// Routes by callsign, kept for the session ("none" cached too). Filled ahead of time for planes near the middle
    /// of the screen, so most taps show the route instantly.
    /// Today's routes from aircraft messages (Airframes). One ~600 KB download, used for every tap for 3 minutes;
    /// fetched only when someone taps a plane (never on a timer), with ETag so an unchanged list costs nothing.
    @ObservationIgnored private var liveRoutes = LiveRouteIndex()
    @ObservationIgnored private var liveRoutesAt: Date = .distantPast
    @ObservationIgnored private var liveRoutesETag: String?
    @ObservationIgnored private var liveRoutesTask: Task<Void, Never>?

    private func ensureLiveRoutes() async {
        if Date().timeIntervalSince(liveRoutesAt) < 180 { return }
        if let t = liveRoutesTask { await t.value; return }
        let client = self.client, etag = liveRoutesETag
        let t = Task { [weak self] in
            let resp = try? await client.get(FeedClient.liveRoutesURL, etag: etag)
            guard let self else { return }
            if let resp, resp.status == 200 {
                let data = resp.data
                let routes = await Task.detached(priority: .userInitiated) { AirframesDecoder.arrdep(data) }.value
                if !routes.isEmpty { self.liveRoutes = LiveRouteIndex(routes) }
                self.liveRoutesETag = resp.headers["etag"]
            }
            if resp != nil { self.liveRoutesAt = Date() }
            self.requestLog[.airframes, default: 0] += 1
            if self.debugLog { print("FMLOG live routes \(resp?.status ?? -1) count=\(self.liveRoutes.count)") }
        }
        liveRoutesTask = t
        await t.value
        liveRoutesTask = nil
    }

    @ObservationIgnored private var routeCache: [String: FlightRoute?] = [:]
    @ObservationIgnored private var routeInFlight: [String: Task<FlightRoute?, Never>] = [:]

    private func route(for cs: String) async -> FlightRoute? {
        if let hit = routeCache[cs] { return hit }
        if let t = routeInFlight[cs] { return await t.value }
        let client = self.client
        let t = Task<FlightRoute?, Never> {
            guard let r = try? await client.get(FeedClient.routeURL(cs)), r.status == 200 else { return nil }
            return DetailDecoder.route(r.data)
        }
        routeInFlight[cs] = t
        let v = await t.value
        routeInFlight[cs] = nil
        routeCache[cs] = .some(v)
        return v
    }

    private func applyRoute(_ route: FlightRoute?, hex: String) {
        details[hex]?.route = route
        details[hex]?.routeChecked = true
        details[hex]?.routeLooksWrong = route.map { !routeFits($0, hex: hex) } ?? false
        resolveRoute(hex: hex)
    }

    /// Combine today's route from aircraft messages, the published schedule, what the plane is doing now and where
    /// its own path says it took off.
    func resolveRoute(hex: String) {
        guard var d = details[hex], let a = store.aircraft[hex] else { return }
        // Wait until the first sources are in, so the card doesn't flash a route and then change it.
        guard d.liveChecked || sampleMode, d.routeChecked || d.trackChecked else { return }
        let p = Geo.Point(lat: a.lat, lon: a.lon)
        let takeoff = d.trackChecked ? RouteResolver.takeoff(from: d.track, airports: catalog.airports) : nil
        var live: (Airport, Airport)?
        let iata = a.callsign.flatMap { catalog.iataFlight(forCallsign: $0) }
        if let lr = liveRoutes.route(registration: a.registration, iataFlight: iata, near: p),
           let o = catalog.airport(code: lr.departure), let dst = catalog.airport(code: lr.destination) {
            live = (o, dst)
        }
        let approach = RouteResolver.landingAirport(plane: p, altitudeFt: a.altitudeFt, verticalRateFpm: a.verticalRateFpm,
                                                    trackDeg: a.trackDeg, onGround: a.onGround, airports: catalog.airports)
        let r = RouteResolver.resolve(route: d.routeChecked ? d.route : nil, live: live, approach: approach,
                                      takeoff: takeoff, pathChecked: d.trackChecked && d.routeChecked,
                                      plane: p, trackDeg: a.trackDeg, onGround: a.onGround)
        if d.resolved != r { d.resolved = r; details[hex] = d; routeVersion &+= 1 }
        if debugLog { timing(hex, "resolved live=\(live.map { "\($0.0.code)-\($0.1.code)" } ?? "none") -> \(r.map { "\($0.origin?.code ?? "?")-\($0.destination?.code ?? "?") \($0.source?.rawValue ?? "")" } ?? "nil")") }
    }

    /// Re-check the selected flight now and then (it may start its approach, or the live list may gain it).
    @ObservationIgnored private var reresolveTask: Task<Void, Never>?
    private func startReresolving(_ hex: String) {
        reresolveTask?.cancel()
        reresolveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, self.selectedHex == hex else { return }
                if self.details[hex]?.resolved?.destination == nil { await self.ensureLiveRoutes() }
                self.resolveRoute(hex: hex)
            }
        }
    }

    private func loadRoute(hex: String, callsign: String?) async {
        guard let cs = callsign, cs.count >= 3, catalog.airline(forCallsign: cs) != nil || cs.first?.isLetter == true else {
            details[hex]?.routeChecked = true; return
        }
        if let hit = routeCache[cs] { applyRoute(hit, hex: hex); timing(hex, "route from cache"); return }
        // A tap goes first: pause the background look-ahead so it can't hold this request up.
        prefetchTask?.cancel()
        applyRoute(await route(for: cs), hex: hex)
        prefetchRoutes()
    }

    /// Look up routes for the airline flights nearest the middle of the view, one every ~0.6 s (adsbdb allows
    /// hundreds a minute), so a tap usually finds the route already here. Stops at 12 per view.
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    func prefetchRoutes() {
        guard !sampleMode else { return }
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))       // wait until the map settles
            guard let self, !Task.isCancelled else { return }
            let c = self.visibleBox.center
            let b = self.visibleBox
            let picks = self.store.aircraft.values
                .filter { !$0.onGround && b.contains(Geo.Point(lat: $0.lat, lon: $0.lon)) }
                .compactMap { a -> (String, Double)? in
                    guard let cs = a.callsign, self.catalog.airline(forCallsign: cs) != nil, self.routeCache[cs] == nil else { return nil }
                    return (cs, Geo.distanceNM(c, Geo.Point(lat: a.lat, lon: a.lon)))
                }
                .sorted { $0.1 < $1.1 }.prefix(12)
            for (cs, _) in picks {
                if Task.isCancelled { return }
                _ = await self.route(for: cs)
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    func routeFits(_ r: FlightRoute, hex: String) -> Bool {
        guard let a = store.aircraft[hex], let o = r.origin, let d = r.destination else { return true }
        return RouteCheck.fits(plane: Geo.Point(lat: a.lat, lon: a.lon), trackDeg: a.trackDeg, onGround: a.onGround,
                               origin: Geo.Point(lat: o.lat, lon: o.lon), destination: Geo.Point(lat: d.lat, lon: d.lon))
    }

    private func loadPhoto(hex: String, registration: String?) async {
        let r = try? await client.get(FeedClient.photoURL(hex))
        var photo = r.flatMap { $0.status == 200 ? DetailDecoder.photo($0.data) : nil }
        if photo == nil, let reg = registration, let u = URL(string: "https://api.planespotters.net/pub/photos/reg/\(reg)") {
            photo = (try? await client.get(u)).flatMap { $0.status == 200 ? DetailDecoder.photo($0.data) : nil }
        }
        details[hex]?.photo = photo
        details[hex]?.photoChecked = true
    }

    /// Flight path so far from adsb.lol (one request per tapped plane, from the share of the daily budget the map
    /// never touches). If the budget is spent, the trail still grows from what this app has seen.
    private func loadTrack(hex: String) async {
        guard planner.lolOneOffAllowed(now: Date()) else { details[hex]?.trackChecked = true; resolveRoute(hex: hex); return }
        planner.countLol(Date())
        requestLog[.adsblol, default: 0] += 1
        if debugLog { print("FMLOG \(Date().timeIntervalSince1970) REQ adsblol trace \(hex)") }
        let r = try? await client.get(FeedClient.traceURL(hex))
        if let rem = r?.headers["x-ratelimit-remaining"].flatMap({ Int($0.split(separator: ",").first ?? "") }) { planner.lolRemaining = rem }
        let data = r?.status == 200 ? r?.data : nil
        let pts = await Task.detached(priority: .userInitiated) { data.map(DetailDecoder.trace) ?? [] }.value
        details[hex]?.track = pts
        details[hex]?.trackChecked = true
        routeVersion &+= 1
        resolveRoute(hex: hex)
    }

    /// The trail to draw: adsb.lol's path for this flight, then what we've seen since, ending at the plane.
    func trail(for hex: String) -> [TrackPoint] {
        var pts = details[hex]?.track ?? []
        let last = pts.last?.time ?? .distantPast
        pts += (breadcrumbs[hex] ?? []).filter { $0.time > last }
        return pts
    }

    func loadWeather(_ a: Airport) {
        guard !sampleMode, weather[a.icao] == nil || Date().timeIntervalSince(weather[a.icao]?.observed ?? .distantPast) > 1800 else { return }
        Task {
            if let r = try? await client.get(FeedClient.metarURL(a.icao)), let w = DetailDecoder.metar(r.data, icao: a.icao) {
                weather[a.icao] = w
            }
        }
    }

    /// Planes near an airport right now (on the ground there, and in the air within 30 NM).
    func traffic(near a: Airport) -> (ground: [Aircraft], air: [Aircraft]) {
        let p = Geo.Point(lat: a.lat, lon: a.lon)
        var g: [Aircraft] = [], air: [Aircraft] = []
        for x in store.aircraft.values {
            let d = Geo.distanceNM(p, Geo.Point(lat: x.lat, lon: x.lon))
            if x.onGround, d < 3 { g.append(x) } else if !x.onGround, d < 30 { air.append(x) }
        }
        return (g.sorted { $0.title < $1.title }, air.sorted { ($0.altitudeFt ?? 0) < ($1.altitudeFt ?? 0) })
    }

    /// Planes nearest you (or the map's center when location is off), closest first.
    func overhead(limit: Int = 40) -> (from: Geo.Point, usingLocation: Bool, list: [(Aircraft, Double, Double)]) {
        let origin = userLocation.map { Geo.Point(lat: $0.latitude, lon: $0.longitude) } ?? visibleBox.center
        let now = Date()
        let list = store.aircraft.values.filter { !$0.onGround && settings.filter.allows($0) }.map { a -> (Aircraft, Double, Double) in
            let p = displayPosition(a, at: now)
            return (a, Geo.distanceNM(origin, p), Geo.bearing(origin, p))
        }.sorted { $0.1 < $1.1 }.prefix(limit)
        return (origin, userLocation != nil, Array(list))
    }

    // MARK: search

    private func searchChanged() {
        searchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { search = SearchResults(); return }
        let up = q.uppercased().replacingOccurrences(of: " ", with: "")
        let cs = catalog.callsign(fromFlightNumber: up)
        var r = SearchResults()
        r.airlines = catalog.searchAirlines(q, limit: 3)
        // "delta" also finds Delta's planes on the map (by the airline's callsign prefix).
        let airlinePrefixes = q.count >= 3 ? Set(r.airlines.prefix(1).map(\.icao)) : []
        r.live = store.aircraft.values.filter { a in
            if let c = a.callsign, airlinePrefixes.contains(where: { c.hasPrefix($0) && c.dropFirst(3).first?.isNumber == true }) { return true }
            return [a.callsign, a.registration, a.typeCode, a.hex.uppercased(), a.squawk].contains { s in
                guard let s = s?.uppercased() else { return false }
                return s.hasPrefix(up) || (cs != nil && s == cs)
            }
        }.sorted { ($0.altitudeFt ?? -1) > ($1.altitudeFt ?? -1) }.prefix(8).map { $0 }
        r.airports = catalog.searchAirports(q, near: visibleBox.center, limit: 6)
        search = r
        guard !sampleMode else { return }
        let intents = SearchIntent.parse(q, catalog: catalog).filter { if case .text = $0 { return false }; return true }
        guard !intents.isEmpty else { return }
        search.lookingUp = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard let self, !Task.isCancelled else { return }
            var found: [String: Aircraft] = [:]
            for intent in intents.prefix(3) {
                guard let u = FeedClient.searchURL(intent) else { continue }
                // Share adsb.fi's 1-per-second limit with the map.
                while !self.planner.available(.adsbfi, now: Date()) {
                    try? await Task.sleep(for: .milliseconds(150))
                    if Task.isCancelled { return }
                }
                self.planner.lastRequest[.adsbfi] = Date()
                self.requestLog[.adsbfi, default: 0] += 1
                if let resp = try? await self.client.get(u), let res = try? FeedDecoder.readsb(resp.data, feed: .adsbfi) {
                    for a in res.aircraft { found[a.hex] = a }
                }
                if Task.isCancelled { return }
            }
            let liveHexes = Set(self.search.live.map(\.hex))
            self.search.worldwide = found.values.filter { !liveHexes.contains($0.hex) }.sorted { $0.title < $1.title }
            self.search.lookingUp = false
        }
    }

    /// Jump to a plane found by a worldwide search.
    func open(_ a: Aircraft) {
        store.merge([a], coverage: nil, now: Date())
        storeVersion &+= 1
        centerRequest = CenterRequest(center: a.coordinate, spanDeg: 3)
        select(a.hex)
        showingSearch = false
        searchText = ""
    }

    func open(_ airport: Airport) {
        centerRequest = CenterRequest(center: CLLocationCoordinate2D(latitude: airport.lat, longitude: airport.lon), spanDeg: 0.5)
        selectAirport(airport)
        showingSearch = false
        searchText = ""
    }

    func filterTo(_ airline: Catalog.Airline) {
        settings.filter.airlineICAO = airline.icao
        showingSearch = false
        searchText = ""
    }

    // MARK: saved planes

    func isSaved(_ a: Aircraft) -> Bool { savedEntry(for: a) != nil }

    func savedEntry(for a: Aircraft) -> SavedPlane? {
        saved.first { s in (s.hex != nil && s.hex == a.hex) || (a.registration.map(SavedPlane.normalize) == s.registration) }
    }

    /// Save (or open the existing entry for) a plane on the map.
    func save(_ a: Aircraft, kind: SavedPlane.Kind = .following) {
        guard let reg = a.registration else { return }
        if let i = saved.firstIndex(where: { $0.registration == SavedPlane.normalize(reg) }) {
            saved[i].learn(from: a); editingSaved = saved[i]; return
        }
        var p = SavedPlane(registration: reg, hex: a.hex, kind: kind)
        p.learn(from: a)
        saved.insert(p, at: 0)
        savedStatus[p.registration] = a.onGround ? .onGround(a) : .flying(a)
        editingSaved = p
    }

    /// Save by typing a tail number (works for planes that aren't flying right now).
    @discardableResult
    func save(registration raw: String, kind: SavedPlane.Kind, note: String, flownOn: Date?, notify: Bool) -> SavedPlane? {
        let reg = SavedPlane.normalize(raw)
        guard reg.count >= 2 else { return nil }
        if let i = saved.firstIndex(where: { $0.registration == reg }) {
            saved[i].kind = kind; saved[i].note = note; saved[i].flownOn = flownOn; saved[i].notify = notify
            return saved[i]
        }
        let p = SavedPlane(registration: reg, hex: NNumber.icao(reg), kind: kind, note: note, flownOn: flownOn, notify: notify)
        saved.insert(p, at: 0)
        Task { await refreshSaved() }
        return p
    }

    func update(_ p: SavedPlane) {
        if let i = saved.firstIndex(where: { $0.registration == p.registration }) { saved[i] = p }
        if p.notify { Notifier.askOnce() }
    }

    func remove(_ p: SavedPlane) {
        saved.removeAll { $0.registration == p.registration }
        savedStatus[p.registration] = nil
    }

    /// Show a saved plane on the map (jump there when it's live).
    func show(_ p: SavedPlane) {
        showingSaved = false
        if case .flying(let a)? = savedStatus[p.registration] { open(a); return }
        if case .onGround(let a)? = savedStatus[p.registration] { open(a); return }
        if let lat = p.lastLat, let lon = p.lastLon {
            centerRequest = CenterRequest(center: .init(latitude: lat, longitude: lon), spanDeg: 2)
        }
    }

    private func startSavedLoop() {
        guard savedLoop == nil, !sampleMode else { return }
        savedLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshSaved()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// One worldwide lookup for every saved plane at once (adsb.fi takes a comma list of transponder codes), plus a
    /// one-off registration lookup for any saved plane whose code we don't know yet. Shares adsb.fi's 1/s limit.
    func refreshSaved() async {
        guard !sampleMode else { return }          // sample mode never touches the network
        guard !saved.isEmpty else { savedStatus = [:]; return }
        let now = Date()
        var byHex: [String: Aircraft] = [:]
        // Planes already on the map need no request.
        for p in saved { if let h = p.hex, let a = store.aircraft[h] { byHex[h] = a } }
        let need = saved.compactMap(\.hex).filter { byHex[$0] == nil }
        for chunk in stride(from: 0, to: need.count, by: 40).map({ Array(need[$0..<min($0 + 40, need.count)]) }) {
            await waitForAdsbFi()
            if let u = URL(string: "https://opendata.adsb.fi/api/v2/icao/\(chunk.joined(separator: ","))"),
               let r = try? await client.get(u), let res = try? FeedDecoder.readsb(r.data, feed: .adsbfi) {
                for a in res.aircraft { byHex[a.hex] = a }
            }
        }
        for p in saved where p.hex == nil {
            await waitForAdsbFi()
            if let u = URL(string: "https://opendata.adsb.fi/api/v2/registration/\(p.registration)"),
               let r = try? await client.get(u), let res = try? FeedDecoder.readsb(r.data, feed: .adsbfi), let a = res.aircraft.first {
                byHex[a.hex] = a
                if let i = saved.firstIndex(where: { $0.registration == p.registration }) { saved[i].hex = a.hex }
            }
        }
        var status: [String: SavedStatus] = [:]
        var states: [String: WatchEvents.State] = [:]
        for (i, p) in saved.enumerated() {
            let a = p.hex.flatMap { byHex[$0] }
            if let a {
                saved[i].learn(from: a)
                status[p.registration] = a.onGround ? .onGround(a) : .flying(a)
            } else {
                status[p.registration] = p.hex == nil ? .unknownCode : .notTracked
            }
            states[p.registration] = WatchEvents.state(a)
        }
        savedStatus = status
        savedCheckedAt = now
        let events = WatchEvents.events(previous: lastWatch, current: states,
                                        alertsOn: Set(saved.filter(\.notify).map(\.registration)))
        for e in events {
            guard let p = saved.first(where: { $0.registration == e.registration }) else { continue }
            Notifier.post(event: e, plane: p, catalog: catalog)
        }
        lastWatch = states
        SavedStore.saveWatch(states)
    }

    private func waitForAdsbFi() async {
        while !planner.available(.adsbfi, now: Date()) {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
        planner.lastRequest[.adsbfi] = Date()
        requestLog[.adsbfi, default: 0] += 1
    }

    // MARK: sample mode (offline, for tests and screenshots)

    private func loadSample() {
        guard let u = Bundle.main.url(forResource: "sample_planes", withExtension: "json"),
              let d = try? Data(contentsOf: u), var res = try? FeedDecoder.readsb(d, feed: .sample, fetchedAt: Date()) else { return }
        let c = Geo.Point(lat: 34.2, lon: -84.6)
        if UserDefaults.standard.bool(forKey: "sampleCompass") {
            for (i, trk) in [0.0, 90, 180, 270].enumerated() {
                let p = Geo.destination(c, bearingDeg: trk, distanceNM: 20)
                res.aircraft.append(Aircraft(hex: "c0000\(i)", callsign: "TEST\(Int(trk))", typeCode: "B738", category: "A3",
                                             lat: p.lat, lon: p.lon, altitudeFt: 30000, groundSpeedKt: 1, trackDeg: trk, feed: .sample))
            }
        }
        // Lag test: one parked marker plane (pure cyan) at a fixed spot; MapCanvas draws a magenta ring there with
        // MapKit itself, so any gap between the two on screen is how far planes trail the map.
        if lagTest {
            res.aircraft.removeAll { Geo.distanceNM(Geo.Point(lat: $0.lat, lon: $0.lon), Self.lagMarker) < 60 }
            res.aircraft.append(Aircraft(hex: Self.lagMarkerHex, callsign: "MARKER", typeCode: "B738", category: "A3",
                                         lat: Self.lagMarker.lat, lon: Self.lagMarker.lon, altitudeFt: 30000,
                                         groundSpeedKt: 0, trackDeg: 0, feed: .sample))
        }
        // Speed test: N made-up planes spread over the lower 48 (never shown outside -sampleStress).
        let stress = UserDefaults.standard.integer(forKey: "sampleStress")
        if stress > 0 {
            var rng = SystemRandomNumberGenerator()
            let types = ["B738", "A320", "A321", "B77W", "E75L", "CRJ9", "C172", "DH8D", "B789", "EC35"]
            let cats = ["A3", "A3", "A3", "A5", "A2", "A2", "A1", "A2", "A5", "A7"]
            for i in 0..<stress {
                let k = Int.random(in: 0..<types.count, using: &rng)
                let ground = Int.random(in: 0..<10, using: &rng) == 0
                let la = Double.random(in: 26...48, using: &rng), lo = Double.random(in: -123 ... -70, using: &rng)
                if lagTest, Geo.distanceNM(Geo.Point(lat: la, lon: lo), Self.lagMarker) < 60 { continue }
                res.aircraft.append(Aircraft(hex: String(format: "f%05x", i), callsign: String(format: "TST%d", i), typeCode: types[k],
                                             category: cats[k], lat: la, lon: lo,
                                             altitudeFt: ground ? nil : Int.random(in: 1000...41000, using: &rng), onGround: ground,
                                             groundSpeedKt: ground ? 0 : Double.random(in: 120...520, using: &rng), trackDeg: Double.random(in: 0..<360, using: &rng),
                                             feed: .sample))
            }
        }
        store.merge(res.aircraft, coverage: nil, now: Date())
        storeVersion &+= 1
        status.lastUpdate = Date(); status.activeFeed = .sample
        // Keep the sample alive: re-stamp positions forward every few seconds so nothing ages out.
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let now = Date()
                let moved = self.store.aircraft.values.map { a -> Aircraft in
                    var b = a; let p = Motion.predicted(a, at: now); b.lat = p.lat; b.lon = p.lon; b.positionTime = now; return b
                }
                self.store.merge(moved, coverage: nil, now: now)
                self.storeVersion &+= 1
                self.status.lastUpdate = now
            }
        }
        if UserDefaults.standard.bool(forKey: "sampleSaved") { loadSampleSaved() }
        applyTestLaunchArgs()
        if let pick = UserDefaults.standard.string(forKey: "select") {
            if let a = store.aircraft.values.first(where: { $0.callsign == pick || $0.hex == pick }) { select(a.hex) }
        }
    }

    /// Screenshot/test states (only read with -uiTest YES).
    func applyTestLaunchArgs() {
        let d = UserDefaults.standard
        guard uiTest else { return }
        if d.bool(forKey: "radar") { settings.showRadar = true }
        if let look = d.string(forKey: "look").flatMap(MapLook.init(rawValue:)) { settings.look = look }
        if let code = d.string(forKey: "airport"), let a = catalog.airport(code: code) { selectAirport(a) }
        if let q = d.string(forKey: "search") { showingSearch = true; searchText = q }
        // -tapAfter N: wait N extra seconds before the test tap (lets the route prefetch run, like a user looking first).
        if d.bool(forKey: "tapAirline"), d.double(forKey: "tapAfter") > 0, !tapDelayed {
            tapDelayed = true
            Task { try? await Task.sleep(for: .seconds(d.double(forKey: "tapAfter"))); applyTestLaunchArgs() }
            return
        }
        if d.integer(forKey: "tapEach") > 0, !tapDelayed {
            tapDelayed = true
            let n = d.integer(forKey: "tapEach")
            Task { [weak self] in
                guard let self else { return }
                let b = self.visibleBox
                let picks = self.store.aircraft.values.filter { b.contains(Geo.Point(lat: $0.lat, lon: $0.lon)) && !$0.onGround
                    && ($0.callsign.map { self.catalog.airline(forCallsign: $0) != nil } ?? false) }.sorted { $0.hex < $1.hex }.prefix(n)
                for a in picks {
                    self.select(a.hex)
                    try? await Task.sleep(for: .seconds(4))
                    let r = self.details[a.hex]?.resolved
                    print("FMEACH \(a.callsign ?? a.hex) \(a.registration ?? "-") -> \(r?.origin?.code ?? "?") to \(r?.destination?.code ?? "UNKNOWN") [\(r?.source?.rawValue ?? (r == nil ? "pending" : "origin only"))]")
                }
                print("FMEACH done")
            }
            return
        }
        if d.bool(forKey: "tapAirline") {
            // Live tap test: select an airline flight in view (has a callsign like DAL123), as a finger tap would.
            // -tapCallsign XXX picks that flight if it's in view.
            let b = visibleBox
            let want = d.string(forKey: "tapCallsign")
            let cands = store.aircraft.values.filter({ b.contains(Geo.Point(lat: $0.lat, lon: $0.lon)) && !$0.onGround
                && ($0.callsign.map { catalog.airline(forCallsign: $0) != nil } ?? false) }).sorted(by: { $0.hex < $1.hex })
            if let a = cands.first(where: { want != nil && $0.callsign == want }) ?? cands.first { select(a.hex) }
        }
        switch d.string(forKey: "sheet") {
        case "settings": showingSettings = true
        case "filters": showingFilters = true
        case "overhead": showingOverhead = true
        case "saved": showingSaved = true
        default: break
        }
    }

    /// Made-up saved list for screenshots: two planes from the sample snapshot, one not flying.
    private func loadSampleSaved() {
        SavedStore.disabled = true          // never write sample entries over the real list
        var list: [SavedPlane] = []
        let picks = store.aircraft.values.filter { $0.registration != nil && !$0.onGround && ($0.callsign ?? "").hasPrefix("DAL") }
            .sorted { $0.hex < $1.hex }.prefix(2)
        for (i, a) in picks.enumerated() {
            var p = SavedPlane(registration: a.registration!, hex: a.hex, kind: i == 0 ? .flownOn : .following,
                               note: i == 0 ? "Sample: a flight I took" : "", flownOn: i == 0 ? Date(timeIntervalSince1970: 1_750_000_000) : nil,
                               notify: i == 1)
            p.learn(from: a); list.append(p)
            savedStatus[p.registration] = .flying(a)
        }
        var old = SavedPlane(registration: "N12345", kind: .following, note: "Sample: not flying today")
        old.typeCode = "C172"; old.lastSeen = Date(timeIntervalSince1970: 1_793_000_000)
        list.append(old); savedStatus[old.registration] = .notTracked
        saved = list
        savedCheckedAt = Date()
    }

    private func loadSampleDetails(_ hex: String) {
        guard let a = store.aircraft[hex] else { return }
        var d = FlightDetails(routeChecked: true, photoChecked: true, trackChecked: true)
        d.liveChecked = true
        if let u = Bundle.main.url(forResource: "sample_route", withExtension: "json"), let data = try? Data(contentsOf: u),
           let r = DetailDecoder.route(data), r.callsign == a.callsign {
            d.route = r
            d.routeLooksWrong = !routeFits(r, hex: hex)
            d.routeChecked = true
            // The real path this plane flew (adsb.lol), shifted so it ends where the sample plane is now.
            if let tu = Bundle.main.url(forResource: "sample_trace", withExtension: "json"), let td = try? Data(contentsOf: tu) {
                var pts = DetailDecoder.trace(td)
                if let last = pts.last {
                    let shift = Date().timeIntervalSince(last.time) - 5
                    pts = pts.map { var p = $0; p.time = p.time.addingTimeInterval(shift); return p }
                }
                d.track = pts
            }
        }
        details[hex] = d
        resolveRoute(hex: hex)
    }
}
