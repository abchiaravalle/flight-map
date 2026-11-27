import XCTest


final class DecoderTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let b = Bundle(for: DecoderTests.self)
        let url = try XCTUnwrap(b.url(forResource: name, withExtension: "json"), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }

    func testAdsbFiV3() throws {
        let now = Date(timeIntervalSince1970: 1_795_745_482)
        let r = try FeedDecoder.readsb(try fixture("adsbfi_v3_point"), feed: .adsbfi, fetchedAt: now)
        XCTAssertEqual(r.aircraft.count, 95)
        let dal = try XCTUnwrap(r.aircraft.first { $0.hex == "a69f90" })
        XCTAssertEqual(dal.callsign, "DAL500")           // trailing spaces trimmed
        XCTAssertEqual(dal.registration, "N526DN")
        XCTAssertEqual(dal.typeCode, "A359")
        XCTAssertEqual(dal.altitudeFt, 40000)
        XCTAssertEqual(dal.kind, .heavy)
        XCTAssertFalse(dal.onGround)
        XCTAssertEqual(dal.positionSource, .adsb)
        XCTAssertEqual(dal.trackDeg ?? 0, 285.98, accuracy: 0.01)
        XCTAssertEqual(dal.positionTime.timeIntervalSince(now), -0.386, accuracy: 0.01)
        // "alt_baro": "ground" -> on the ground with no altitude
        let ground = r.aircraft.filter(\.onGround)
        XCTAssertEqual(ground.count, 15)
        XCTAssertTrue(ground.allSatisfy { $0.altitudeFt == nil })
    }

    func testAdsbLol() throws {
        let r = try FeedDecoder.readsb(try fixture("adsblol_point"), feed: .adsblol)
        XCTAssertEqual(r.aircraft.count, 4)
        XCTAssertTrue(r.aircraft.allSatisfy { $0.feed == .adsblol })
        XCTAssertEqual(r.aircraft.first?.callsign, "TSC107")
    }

    func testAdsbFiCallsignLookup() throws {
        let r = try FeedDecoder.readsb(try fixture("adsbfi_v2_callsign"), feed: .adsbfi)
        XCTAssertEqual(r.aircraft.map(\.hex), ["a69f90"])
    }

    func testEmptyAndJunk() throws {
        let empty = #"{"ac":[],"msg":"No error","now":1795746260000,"total":0}"#.data(using: .utf8)!
        XCTAssertEqual(try FeedDecoder.readsb(empty, feed: .adsbfi).aircraft.count, 0)
        XCTAssertThrowsError(try FeedDecoder.readsb("<html>blocked</html>".data(using: .utf8)!, feed: .adsbfi))
        // A row with no position is skipped, not a crash.
        let nopos = #"{"ac":[{"hex":"abc123","flight":"TEST1"}]}"#.data(using: .utf8)!
        XCTAssertEqual(try FeedDecoder.readsb(nopos, feed: .adsbfi).aircraft.count, 0)
    }

    func testOpenSkyStates() throws {
        let r = try FeedDecoder.openSky(try fixture("opensky_states"))
        XCTAssertGreaterThan(r.aircraft.count, 3)
        let jza = try XCTUnwrap(r.aircraft.first { $0.hex == "c035bf" })
        XCTAssertEqual(jza.callsign, "JZA569")
        // 3672.84 m -> 12,050 ft; 136.91 m/s -> 266 kt; -5.2 m/s -> -1,024 ft/min
        XCTAssertEqual(jza.altitudeFt, 12050)
        XCTAssertEqual(jza.groundSpeedKt ?? 0, 266.1, accuracy: 0.2)
        XCTAssertEqual(jza.verticalRateFpm, -1024)
        XCTAssertEqual(jza.feed, .opensky)
        XCTAssertNil(jza.registration)
    }

    func testRoutePhotoTrackMetar() throws {
        let route = try XCTUnwrap(DetailDecoder.route(try fixture("adsbdb_callsign")))
        XCTAssertEqual(route.callsign, "DAL500")
        XCTAssertEqual(route.iataFlight, "DL500")
        XCTAssertEqual(route.airlineName, "Delta Air Lines")
        XCTAssertNotNil(route.origin)
        XCTAssertNotNil(route.destination)
        XCTAssertNil(DetailDecoder.route(#"{"response":"unknown callsign"}"#.data(using: .utf8)!))

        let photo = try XCTUnwrap(DetailDecoder.photo(try fixture("planespotters")))
        XCTAssertTrue(photo.thumbnail.absoluteString.hasPrefix("https://t.plnspttrs.net/"))
        XCTAssertNotNil(photo.photographer)
        XCTAssertNil(DetailDecoder.photo(#"{"photos":[]}"#.data(using: .utf8)!))

        let track = DetailDecoder.track(try fixture("opensky_track"))
        XCTAssertGreaterThan(track.count, 10)
        XCTAssertEqual(track.first?.lat ?? 0, 33.6347, accuracy: 0.0001)   // departed Atlanta
        XCTAssertEqual(track.first?.altitudeFt, 997)

        let wx = try XCTUnwrap(DetailDecoder.metar(try fixture("metar"), icao: "KCHA"))
        XCTAssertEqual(wx.category, "MVFR")
        XCTAssertEqual(wx.windKt, 16)
        XCTAssertEqual(wx.gustKt, 21)
        XCTAssertEqual(wx.weather, "-RA")
        let egll = try XCTUnwrap(DetailDecoder.metar(try fixture("metar"), icao: "EGLL"))
        XCTAssertEqual(egll.visibility, "6+")
    }
}

final class GeoTests: XCTestCase {
    func testDistanceAndBearing() {
        let atl = Geo.Point(lat: 33.6367, lon: -84.4281), jfk = Geo.Point(lat: 40.6398, lon: -73.7789)
        XCTAssertEqual(Geo.distanceNM(atl, jfk), 660, accuracy: 3)   // published great-circle 760 mi = 660 NM
        XCTAssertEqual(Geo.bearing(atl, jfk), 46, accuracy: 2)
        let p = Geo.destination(atl, bearingDeg: 90, distanceNM: 60)
        XCTAssertEqual(Geo.distanceNM(atl, p), 60, accuracy: 0.01)
    }

    func testAntimeridianBox() {
        let b = GeoBox(south: 10, west: 170, north: 20, east: -170)
        XCTAssertTrue(b.crossesAntimeridian)
        XCTAssertEqual(b.lonSpan, 20, accuracy: 1e-9)
        XCTAssertTrue(b.contains(Geo.Point(lat: 15, lon: 179)))
        XCTAssertTrue(b.contains(Geo.Point(lat: 15, lon: -175)))
        XCTAssertFalse(b.contains(Geo.Point(lat: 15, lon: 0)))
    }

    func testSmallViewIsOneSnappedCircle() {
        let box = GeoBox(center: Geo.Point(lat: 35.03, lon: -85.2), latSpan: 1.2, lonSpan: 1.5)
        let (cells, complete) = Coverage.cells(for: box)
        XCTAssertTrue(complete)
        XCTAssertEqual(cells.count, 1)
        XCTAssertLessThanOrEqual(cells[0].radiusNM, 250)
        // A tiny pan lands in the same cell (no new request just for nudging the map).
        let box2 = GeoBox(center: Geo.Point(lat: 35.031, lon: -85.201), latSpan: 1.2, lonSpan: 1.5)
        XCTAssertEqual(Coverage.cells(for: box2).cells.first?.key, cells[0].key)
    }

    /// Every point in a wide view must sit inside at least one requested circle.
    func testWideViewFullyCovered() {
        for box in [GeoBox(center: Geo.Point(lat: 38, lon: -96), latSpan: 24, lonSpan: 58),
                    GeoBox(center: Geo.Point(lat: 52, lon: 10), latSpan: 18, lonSpan: 30),
                    GeoBox(center: Geo.Point(lat: 0, lon: 179), latSpan: 10, lonSpan: 16)] {
            let (cells, complete) = Coverage.cells(for: box, limit: 500)
            XCTAssertTrue(complete)
            var missed = 0, total = 0
            for i in 0...20 { for j in 0...20 {
                let p = Geo.Point(lat: box.south + box.latSpan * Double(i) / 20,
                                  lon: Geo.normalizeLon(box.west + box.lonSpan * Double(j) / 20))
                total += 1
                if !cells.contains(where: { Geo.distanceNM($0.center, p) <= $0.radiusNM }) { missed += 1 }
            } }
            XCTAssertEqual(missed, 0, "\(missed)/\(total) points uncovered for \(box)")
        }
    }

    func testCellLimitKeepsMiddleFirst() {
        let box = GeoBox(center: Geo.Point(lat: 30, lon: 0), latSpan: 120, lonSpan: 300)
        let (cells, complete) = Coverage.cells(for: box, limit: 20)
        XCTAssertFalse(complete)
        XCTAssertEqual(cells.count, 20)
        XCTAssertLessThan(Geo.distanceNM(cells[0].center, box.center), 260)
    }
}

final class MotionTests: XCTestCase {
    func plane(_ t: Date, gs: Double = 480, trk: Double = 90) -> Aircraft {
        Aircraft(hex: "abc123", lat: 35, lon: -85, altitudeFt: 35000, groundSpeedKt: gs, trackDeg: trk, positionTime: t)
    }

    func testDeadReckoning() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let p = Motion.predicted(plane(t0), at: t0.addingTimeInterval(30))
        XCTAssertEqual(Geo.distanceNM(Geo.Point(lat: 35, lon: -85), p), 4.0, accuracy: 0.01)   // 480 kt * 30 s
        XCTAssertGreaterThan(p.lon, -85)
        // Capped: a plane silent for 10 minutes doesn't fly 80 NM away.
        let far = Motion.predicted(plane(t0), at: t0.addingTimeInterval(600))
        XCTAssertEqual(Geo.distanceNM(Geo.Point(lat: 35, lon: -85), far), 480 * Motion.maxExtrapolation / 3600, accuracy: 0.01)
        // Parked plane doesn't creep.
        var parked = plane(t0, gs: 2); parked.onGround = true
        XCTAssertEqual(Motion.predicted(parked, at: t0.addingTimeInterval(30)), Geo.Point(lat: 35, lon: -85))
    }

    func testCorrectionGlidesToZero() {
        let t = Date(timeIntervalSince1970: 1000)
        let c = Motion.Correction.between(shown: Geo.Point(lat: 35.01, lon: -85), newPrediction: Geo.Point(lat: 35, lon: -85), at: t)
        let start = c.apply(to: Geo.Point(lat: 35, lon: -85), at: t)
        XCTAssertEqual(start.lat, 35.01, accuracy: 1e-9)                 // no jump at the moment of update
        let mid = c.apply(to: Geo.Point(lat: 35, lon: -85), at: t.addingTimeInterval(0.8))
        XCTAssertTrue(mid.lat > 35 && mid.lat < 35.01)
        let end = c.apply(to: Geo.Point(lat: 35, lon: -85), at: t.addingTimeInterval(2))
        XCTAssertEqual(end.lat, 35, accuracy: 1e-12)
        // Big jumps are a new fix, not drift: snap.
        XCTAssertEqual(Motion.Correction.between(shown: Geo.Point(lat: 36, lon: -85), newPrediction: Geo.Point(lat: 35, lon: -85), at: t), .none)
    }
}

final class PlannerTests: XCTestCase {
    let cell = CoverageCell(center: Geo.Point(lat: 35, lon: -85), radiusNM: 100)
    let box = GeoBox(center: Geo.Point(lat: 35, lon: -85), latSpan: 3, lonSpan: 3)

    func testAdsbFiOneRequestPerSecond() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 10_000)
        let cells = [cell, CoverageCell(center: Geo.Point(lat: 39, lon: -85), radiusNM: 250)]
        var sent: [Date] = []
        var t = t0
        while t < t0.addingTimeInterval(60) {
            if let r = p.next(cells: cells, complete: true, box: box, now: t) {
                if case .cell(_, let f) = r { XCTAssertEqual(f, .adsbfi) }
                p.willSend(r, now: t); p.succeeded(.adsbfi); sent.append(t)
            }
            t = t.addingTimeInterval(0.25)
        }
        for (a, b) in zip(sent, sent.dropFirst()) { XCTAssertGreaterThanOrEqual(b.timeIntervalSince(a), FeedPlanner.adsbfiSpacing - 1e-9) }
        XCTAssertGreaterThan(sent.count, 40)   // still close to the 1/s ceiling
    }

    func testFailoverAndBudgets() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 20_000)
        p.failed(.adsbfi, status: 429, retryAfter: 30, now: t0)
        guard case .cell(_, .adsblol)? = p.next(cells: [cell], complete: true, box: box, now: t0.addingTimeInterval(1)) else {
            return XCTFail("adsb.lol should take over while adsb.fi rests")
        }
        // adsb.lol's daily budget is never exceeded.
        var t = t0.addingTimeInterval(1), lol = 0
        while t < t0.addingTimeInterval(29) {
            if let r = p.next(cells: [cell], complete: true, box: box, now: t) {
                p.willSend(r, now: t)
                if case .cell(_, .adsblol) = r { lol += 1 }
                p.lastFetched = [:]   // pretend the view keeps changing
            }
            t = t.addingTimeInterval(0.25)
        }
        XCTAssertLessThanOrEqual(lol, 8)   // one every 4 s
        p.lolDay = FeedPlanner.dayKey(t); p.lolCount = FeedPlanner.adsblolDailyBudget
        p.lastRequest[.opensky] = .distantPast
        if case .cell(_, .adsblol)? = p.next(cells: [cell], complete: true, box: box, now: t) { XCTFail("over budget") }
        // After the rest period adsb.fi is used again.
        if case .cell(_, .adsbfi)? = p.next(cells: [cell], complete: true, box: box, now: t0.addingTimeInterval(31)) {} else {
            XCTFail("adsb.fi should be back after Retry-After")
        }
    }

    func testBackoffGrowsAndBlocksLonger() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 30_000)
        p.failed(.adsbfi, status: 500, retryAfter: nil, now: t0)
        XCTAssertEqual(p.backoff[.adsbfi]!.until.timeIntervalSince(t0), 5, accuracy: 0.01)
        p.failed(.adsbfi, status: 500, retryAfter: nil, now: t0)
        XCTAssertEqual(p.backoff[.adsbfi]!.until.timeIntervalSince(t0), 10, accuracy: 0.01)
        p.failed(.adsblol, status: 403, retryAfter: nil, now: t0)
        XCTAssertGreaterThanOrEqual(p.backoff[.adsblol]!.until.timeIntervalSince(t0), 600)
        p.succeeded(.adsbfi)
        XCTAssertEqual(p.backoff[.adsbfi]!.failures, 0)
    }

    func testOpenSkyReserveAndCost() {
        var p = FeedPlanner()
        p.openSkyCredits = FeedPlanner.openSkyReserve
        XCTAssertFalse(p.available(.opensky, now: Date()))
        XCTAssertEqual(FeedPlanner.openSkyCost(GeoBox(center: .init(lat: 0, lon: 0), latSpan: 4, lonSpan: 5)), 1)
        XCTAssertEqual(FeedPlanner.openSkyCost(GeoBox(center: .init(lat: 0, lon: 0), latSpan: 30, lonSpan: 60)), 4)
    }

    func testRequestURLs() {
        XCTAssertEqual(FeedClient.url(for: .cell(cell, .adsbfi)).absoluteString,
                       "https://opendata.adsb.fi/api/v3/lat/35.0000/lon/-85.0000/dist/100")
        XCTAssertEqual(FeedClient.url(for: .cell(cell, .adsblol)).absoluteString,
                       "https://api.adsb.lol/v2/point/35.0000/-85.0000/100")
        let u = FeedClient.url(for: .box(GeoBox(south: 10, west: 170, north: 20, east: -175))).absoluteString
        XCTAssertTrue(u.contains("lomin=170.000&lamax=20.000&lomax=180.000"), u)
    }
}

final class StoreTests: XCTestCase {
    func a(_ hex: String, lat: Double = 35, lon: Double = -85, t: Date, cs: String? = nil, reg: String? = nil) -> Aircraft {
        Aircraft(hex: hex, callsign: cs, registration: reg, lat: lat, lon: lon, altitudeFt: 30000, groundSpeedKt: 400, trackDeg: 0, positionTime: t)
    }

    func testMergeKeepsNewestAndDetails() {
        var s = FlightStore()
        let t0 = Date(timeIntervalSince1970: 50_000)
        s.merge([a("aaa111", t: t0, cs: "DAL1", reg: "N1")], coverage: nil, now: t0)
        // An older copy from an overlapping circle must not move the plane back.
        s.merge([a("aaa111", lat: 34, t: t0.addingTimeInterval(-5))], coverage: nil, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.aircraft["aaa111"]?.lat, 35)
        // OpenSky (no registration) keeps the registration we already had.
        var os = a("aaa111", lat: 35.1, t: t0.addingTimeInterval(2)); os.feed = .opensky
        s.merge([os], coverage: nil, now: t0.addingTimeInterval(2))
        XCTAssertEqual(s.aircraft["aaa111"]?.lat, 35.1)
        XCTAssertEqual(s.aircraft["aaa111"]?.registration, "N1")
        XCTAssertEqual(s.aircraft["aaa111"]?.callsign, "DAL1")
    }

    func testMissingFromFreshReplyIsDroppedAfterGrace() {
        var s = FlightStore()
        let t0 = Date(timeIntervalSince1970: 60_000)
        let cell = CoverageCell(center: Geo.Point(lat: 35, lon: -85), radiusNM: 100)
        s.merge([a("aaa111", t: t0), a("bbb222", lat: 35.5, t: t0)], coverage: .circle(cell), now: t0)
        s.merge([a("aaa111", t: t0.addingTimeInterval(5))], coverage: .circle(cell), now: t0.addingTimeInterval(5))
        XCTAssertNotNil(s.aircraft["bbb222"], "within grace")
        s.merge([a("aaa111", t: t0.addingTimeInterval(25))], coverage: .circle(cell), now: t0.addingTimeInterval(25))
        XCTAssertNil(s.aircraft["bbb222"], "landed / out of range: gone")
        // A plane outside the circle is untouched.
        s.merge([a("ccc333", lat: 45, t: t0.addingTimeInterval(25))], coverage: nil, now: t0.addingTimeInterval(25))
        s.merge([a("aaa111", t: t0.addingTimeInterval(50))], coverage: .circle(cell), now: t0.addingTimeInterval(50))
        XCTAssertNotNil(s.aircraft["ccc333"])
        // Old positions age out.
        s.prune(now: t0.addingTimeInterval(25 + FlightStore.maxPositionAge + 1))
        XCTAssertNil(s.aircraft["ccc333"])
    }

    func testFilter() {
        var f = FlightFilter()
        let t = Date()
        var ground = a("g1", t: t); ground.onGround = true; ground.altitudeFt = nil
        XCTAssertTrue(f.allows(ground))
        f.showGround = false
        XCTAssertFalse(f.allows(ground))
        var emerg = ground; emerg.squawk = "7700"
        XCTAssertTrue(f.allows(emerg), "emergencies always show")
        f = FlightFilter(); f.airlineICAO = "DAL"
        XCTAssertTrue(f.allows(a("d", t: t, cs: "DAL500")))
        XCTAssertFalse(f.allows(a("u", t: t, cs: "UAL311")))
        f = FlightFilter(); f.minAltitudeFt = 31000
        XCTAssertFalse(f.allows(a("x", t: t)))
        XCTAssertFalse(f.isActive == false)
    }

    func testPaletteBands() {
        XCTAssertEqual(AltitudePalette.band(altitudeFt: nil, onGround: true), 0)
        XCTAssertEqual(AltitudePalette.band(altitudeFt: 0, onGround: false), 1)
        XCTAssertEqual(AltitudePalette.band(altitudeFt: 60000, onGround: false), AltitudePalette.bands)
        XCTAssertNotEqual(AltitudePalette.color(altitudeFt: 2000, onGround: false), AltitudePalette.color(altitudeFt: 38000, onGround: false))
    }
}

final class CatalogTests: XCTestCase {
    static let catalog = Catalog.bundled()

    func testAirportsAndAirlines() throws {
        let c = Self.catalog
        XCTAssertGreaterThan(c.airports.count, 4000)
        let atl = try XCTUnwrap(c.airport(code: "ATL"))
        XCTAssertEqual(atl.icao, "KATL")
        XCTAssertTrue(atl.isMajor)
        XCTAssertGreaterThanOrEqual(atl.runwayCount, 5)
        XCTAssertEqual(c.airport(code: "KCHA")?.iata, "CHA")
        XCTAssertEqual(c.airline(forCallsign: "DAL500")?.name, "Delta Air Lines")
        XCTAssertNil(c.airline(forCallsign: "N125Q"))
        XCTAssertEqual(c.callsign(fromFlightNumber: "DL500"), "DAL500")
        XCTAssertEqual(c.callsign(fromFlightNumber: "dl 0500"), "DAL500")
        XCTAssertEqual(c.callsign(fromFlightNumber: "WN2041"), "SWA2041")
        XCTAssertEqual(c.searchAirports("chatt", near: Geo.Point(lat: 35, lon: -85)).first?.iata, "CHA")
        XCTAssertEqual(c.searchAirports("chatt", near: Geo.Point(lat: 22, lon: 91)).first?.iata, "CGP")
        XCTAssertEqual(c.searchAirports("LHR").first?.icao, "EGLL")
        XCTAssertEqual(c.searchAirlines("delta").first?.icao, "DAL")
        let near = c.nearestAirports(to: Geo.Point(lat: 35.03, lon: -85.2), limit: 1)
        XCTAssertEqual(near.first?.iata, "CHA")
    }

    func testSearchIntent() {
        let c = Self.catalog
        XCTAssertEqual(SearchIntent.parse("DL500", catalog: c).first, .callsign("DAL500"))
        XCTAssertTrue(SearchIntent.parse("N526DN", catalog: c).contains(.registration("N526DN")))
        XCTAssertTrue(SearchIntent.parse("G-XLEA", catalog: c).contains(.registration("G-XLEA")))
        XCTAssertTrue(SearchIntent.parse("a69f90", catalog: c).contains(.hex("a69f90")))
        XCTAssertEqual(SearchIntent.parse("7700", catalog: c).first, .squawk("7700"))
        XCTAssertEqual(SearchIntent.parse("swa2041", catalog: c).first, .callsign("SWA2041"))
        XCTAssertEqual(SearchIntent.parse("  ", catalog: c), [])
    }

    func testUnits() {
        var u = Units()
        XCTAssertEqual(u.altitude(37000), "37,000 ft")
        XCTAssertEqual(u.altitudeShort(37000, onGround: false), "FL370")
        XCTAssertEqual(u.altitudeShort(4500, onGround: false), "4.5k")
        XCTAssertEqual(u.altitudeShort(nil, onGround: true), "GND")
        XCTAssertEqual(u.speed(494.2), "494 kt")
        XCTAssertEqual(u.verticalRate(-1024), "↓ 1,024 ft/min")
        XCTAssertEqual(u.verticalRate(20), "Level")
        u.altitude = .meters; u.speed = .kmh; u.distance = .km
        XCTAssertEqual(u.altitude(37000), "11,278 m")
        XCTAssertEqual(u.speed(100), "185 km/h")
        XCTAssertEqual(u.distance(100), "185 km")
        XCTAssertEqual(PlaneKind.classify(category: "A3", typeCode: "DH8D", onGround: false), .turboprop)
        XCTAssertEqual(PlaneKind.classify(category: "A7", typeCode: "EC35", onGround: false), .helicopter)
        XCTAssertEqual(PlaneKind.classify(category: "A1", typeCode: "C172", onGround: false), .light)
    }
}
