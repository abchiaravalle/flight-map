import XCTest
import MapKit


final class DecoderTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let b = Bundle(for: DecoderTests.self)
        let url = try XCTUnwrap(b.url(forResource: name, withExtension: "json"), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }

    func testReadsbSnapshot() throws {
        let now = Date(timeIntervalSince1970: 1_795_747_333)
        let r = try FeedDecoder.readsb(try fixture("adsblol_point_atl"), feed: .adsblol, fetchedAt: now)
        XCTAssertEqual(r.aircraft.count, 107)   // 114 minus 7 whose owners opted out of tracking
        let dal = try XCTUnwrap(r.aircraft.first { $0.hex == "a45051" })
        XCTAssertEqual(dal.callsign, "DAL2948")          // trailing spaces trimmed
        XCTAssertEqual(dal.registration, "N3771K")
        XCTAssertEqual(dal.typeCode, "B738")
        XCTAssertEqual(dal.altitudeFt, 30400)
        XCTAssertEqual(dal.kind, .jet)
        XCTAssertFalse(dal.onGround)
        XCTAssertEqual(dal.positionSource, .adsb)
        XCTAssertEqual(dal.feed, .adsblol)
        XCTAssertEqual(dal.trackDeg ?? 0, 348.43, accuracy: 0.01)
        XCTAssertEqual(dal.positionTime.timeIntervalSince(now), -0.5, accuracy: 0.01)
        // "alt_baro": "ground" -> on the ground with no altitude
        let ground = r.aircraft.filter(\.onGround)
        XCTAssertEqual(ground.count, 18)
        XCTAssertTrue(ground.allSatisfy { $0.altitudeFt == nil })
        XCTAssertEqual(r.serverTime?.timeIntervalSince1970 ?? 0, 1_795_747_333.02, accuracy: 0.01)
    }

    func testEmptyAndJunk() throws {
        let empty = #"{"ac":[],"msg":"No error","now":1795746260000,"total":0}"#.data(using: .utf8)!
        XCTAssertEqual(try FeedDecoder.readsb(empty, feed: .adsbfi).aircraft.count, 0)
        XCTAssertThrowsError(try FeedDecoder.readsb("<html>blocked</html>".data(using: .utf8)!, feed: .adsbfi))
        // A row with no position is skipped, not a crash.
        let nopos = #"{"ac":[{"hex":"abc123","flight":"TEST1"}]}"#.data(using: .utf8)!
        XCTAssertEqual(try FeedDecoder.readsb(nopos, feed: .adsbfi).aircraft.count, 0)
    }

    /// Aircraft whose owners opted out (FAA LADD = dbFlags 8, privacy ICAO address = 4) never appear.
    func testPrivacyOptOutsAreDropped() throws {
        let d = try fixture("adsblol_point_atl")
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any])
        let rows = try XCTUnwrap(raw["ac"] as? [[String: Any]])
        let flagged = rows.filter { (($0["dbFlags"] as? Int) ?? 0) & 12 != 0 }.compactMap { $0["hex"] as? String }
        XCTAssertGreaterThan(flagged.count, 0, "fixture should contain opted-out planes")
        let kept = Set(try FeedDecoder.readsb(d, feed: .adsbfi).aircraft.map(\.hex))
        XCTAssertTrue(Set(flagged).isDisjoint(with: kept))
        let mil = #"{"ac":[{"hex":"ae1234","lat":35,"lon":-85,"dbFlags":1}]}"#.data(using: .utf8)!
        XCTAssertEqual(try FeedDecoder.readsb(mil, feed: .adsbfi).aircraft.first?.military, true)
    }

    func testRoutePhotoTrackMetar() throws {
        let route = try XCTUnwrap(DetailDecoder.route(try fixture("route_sample")))
        XCTAssertEqual(route.callsign, "TST500")
        XCTAssertEqual(route.iataFlight, "DL500")
        XCTAssertEqual(route.airlineName, "Delta Air Lines")
        XCTAssertEqual(route.origin?.iata, "ATL")
        XCTAssertEqual(route.destination?.icao, "KJFK")
        XCTAssertNil(DetailDecoder.route(#"{"response":"unknown callsign"}"#.data(using: .utf8)!))

        let photo = try XCTUnwrap(DetailDecoder.photo(try fixture("planespotters")))
        XCTAssertTrue(photo.thumbnail.absoluteString.hasSuffix("_280.jpg"), "prefers the large thumbnail")
        XCTAssertEqual(photo.photographer, "Thomas Noack")
        XCTAssertEqual(photo.link?.host, "www.planespotters.net")
        XCTAssertNil(DetailDecoder.photo(#"{"photos":[]}"#.data(using: .utf8)!))

        // Full trace holds several days of legs; only the current flight (last leg-start flag) is kept.
        let track = DetailDecoder.trace(try fixture("adsblol_trace"))
        XCTAssertEqual(track.count, 452)
        XCTAssertEqual(track.first?.lat ?? 0, 33.639241, accuracy: 1e-6)   // starts on the ground at Atlanta
        XCTAssertTrue(track.first?.onGround ?? false)
        XCTAssertEqual(track.last?.altitudeFt, 40000)
        XCTAssertTrue(zip(track, track.dropFirst()).allSatisfy { $0.time <= $1.time })
        // Privacy-flagged plane: no path at all.
        let ladd = #"{"icao":"abc123","dbFlags":8,"timestamp":1795659253,"trace":[[0,35,-85,30000,400,90,2]]}"#.data(using: .utf8)!
        XCTAssertEqual(DetailDecoder.trace(ladd).count, 0)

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

    func testAdsbFiOneRequestPerSecond() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 10_000)
        let cells = [cell, CoverageCell(center: Geo.Point(lat: 39, lon: -85), radiusNM: 250)]
        var sent: [Date] = []
        var t = t0
        while t < t0.addingTimeInterval(60) {
            if let r = p.next(cells: cells, now: t) {
                if case .cell(_, let f) = r { XCTAssertEqual(f, .adsbfi) }
                p.willSend(r, now: t); p.succeeded(.adsbfi); sent.append(t)
            }
            t = t.addingTimeInterval(0.25)
        }
        for (a, b) in zip(sent, sent.dropFirst()) { XCTAssertGreaterThanOrEqual(b.timeIntervalSince(a), FeedPlanner.adsbfiSpacing - 1e-9) }
        XCTAssertGreaterThan(sent.count, 40)   // still close to the 1/s ceiling
        XCTAssertLessThanOrEqual(sent.count, 55)
    }

    func testFailoverAndBudgets() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 20_000)
        // adsb.lol is never used while adsb.fi is healthy.
        if case .cell(_, .adsblol)? = p.next(cells: [cell], now: t0) { XCTFail("backup used while main is fine") }
        p.failed(.adsbfi, status: 429, retryAfter: 30, now: t0)
        guard case .cell(_, .adsblol)? = p.next(cells: [cell], now: t0.addingTimeInterval(1)) else {
            return XCTFail("adsb.lol should take over while adsb.fi rests")
        }
        var t = t0.addingTimeInterval(1), lol = 0
        while t < t0.addingTimeInterval(29) {
            if let r = p.next(cells: [cell], now: t) {
                p.willSend(r, now: t)
                if case .cell(_, .adsblol) = r { lol += 1 }
                p.lastFetched = [:]   // pretend the view keeps changing
            }
            t = t.addingTimeInterval(0.25)
        }
        XCTAssertLessThanOrEqual(lol, 6)   // one every 5 s
        // Map share of the daily budget is never exceeded, and flight-path lookups keep their own reserve.
        p.lolDay = FeedPlanner.dayKey(t); p.lolCount = FeedPlanner.adsblolDailyBudget
        if case .cell(_, .adsblol)? = p.next(cells: [cell], now: t) { XCTFail("over budget") }
        XCTAssertTrue(p.lolOneOffAllowed(now: t))
        p.lolCount = FeedPlanner.adsblolDailyCap
        XCTAssertFalse(p.lolOneOffAllowed(now: t))
        // The server's own count wins when it is lower than ours.
        p.lolCount = 0; p.lolRemaining = 15
        XCTAssertFalse(p.lolOneOffAllowed(now: t))
        // After the rest period adsb.fi is used again.
        if case .cell(_, .adsbfi)? = p.next(cells: [cell], now: t0.addingTimeInterval(31)) {} else {
            XCTFail("adsb.fi should be back after Retry-After")
        }
    }

    /// A big empty view gets help from adsb.lol, capped per fill, and none once the view is loaded.
    func testFillBurst() {
        var p = FeedPlanner()
        let t0 = Date(timeIntervalSince1970: 40_000)
        let cells = (0..<10).map { CoverageCell(center: Geo.Point(lat: 30 + Double($0), lon: -90), radiusNM: 250) }
        var t = t0, lol = 0, fi = 0
        while t < t0.addingTimeInterval(30) {
            if let r = p.next(cells: cells, now: t) {
                p.willSend(r, now: t)
                if case .cell(_, .adsblol) = r { lol += 1 } else { fi += 1 }
            }
            t = t.addingTimeInterval(0.1)
        }
        XCTAssertGreaterThan(lol, 0)
        XCTAssertLessThanOrEqual(lol, FeedPlanner.burstMax)
        // Every cell got fetched well before 10 s of adsb.fi alone would have done it.
        XCTAssertLessThanOrEqual(lol + fi, 40)
        p.resetBurstIfFilled(cells: cells)
        XCTAssertEqual(p.burstUsed, 0)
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

    func testRequestURLs() {
        XCTAssertEqual(FeedClient.url(for: .cell(cell, .adsbfi)).absoluteString,
                       "https://opendata.adsb.fi/api/v3/lat/35.0000/lon/-85.0000/dist/100")
        XCTAssertEqual(FeedClient.url(for: .cell(cell, .adsblol)).absoluteString,
                       "https://api.adsb.lol/v2/point/35.0000/-85.0000/100")
        XCTAssertEqual(FeedClient.traceURL("a8de33").absoluteString, "https://api.adsb.lol/1/trace/full/a8de33")
        XCTAssertTrue(FeedClient.userAgent.contains("+https://"), "Planespotters requires a contact URL")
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
        // adsb.lol (no type name) keeps the details we already had.
        var os = a("aaa111", lat: 35.1, t: t0.addingTimeInterval(2)); os.feed = .adsblol; os.registration = nil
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
        XCTAssertEqual(u.verticalRate(-1024), "↓ 1,024 fpm")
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


final class RouteCheckTests: XCTestCase {
    // Real planes over north Georgia (adsb.lol, 2026-11-26 21:42 ET) checked against their published routes.
    let atl = Geo.Point(lat: 33.6367, lon: -84.4281)
    func ap(_ lat: Double, _ lon: Double) -> Geo.Point { Geo.Point(lat: lat, lon: lon) }

    func testRealRoutes() {
        // DAL2948 ATL -> GRB: 3 nm off the line, heading for Green Bay. Shown.
        XCTAssertTrue(RouteCheck.fits(plane: ap(34.82, -84.73), trackDeg: 345, onGround: false, origin: atl, destination: ap(44.4851, -88.1296)))
        // DAL2388 listed as SEA -> LAS while over Georgia: hidden.
        XCTAssertFalse(RouteCheck.fits(plane: ap(34.6, -84.2), trackDeg: 20, onGround: false, origin: ap(47.449, -122.309), destination: ap(36.08, -115.152)))
        // Right place, wrong direction (flying away from the destination): hidden.
        XCTAssertFalse(RouteCheck.fits(plane: ap(35.5, -82.0), trackDeg: 200, onGround: false, origin: atl, destination: ap(39.8719, -75.2411)))
        // Parked at the origin gate: shown. Parked somewhere else entirely: hidden.
        XCTAssertTrue(RouteCheck.fits(plane: ap(33.64, -84.43), trackDeg: nil, onGround: true, origin: atl, destination: ap(39.8719, -75.2411)))
        XCTAssertFalse(RouteCheck.fits(plane: ap(41.97, -87.9), trackDeg: nil, onGround: true, origin: atl, destination: ap(39.8719, -75.2411)))
    }
}

final class SavedPlaneTests: XCTestCase {
    /// Every US plane in the saved public snapshot: the FAA rule must give the exact code each one broadcast.
    func testNNumberMatchesRealPlanes() throws {
        let url = try XCTUnwrap(Bundle(for: SavedPlaneTests.self).url(forResource: "nnumber_pairs", withExtension: "json"))
        let pairs = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        XCTAssertGreaterThan(pairs.count, 50)
        var wrong: [String] = []
        for (reg, hex) in pairs where NNumber.icao(reg) != hex { wrong.append("\(reg): got \(NNumber.icao(reg) ?? "nil"), real \(hex)") }
        XCTAssertEqual(wrong, [])
        XCTAssertEqual(NNumber.icao("N1"), "a00001")
        XCTAssertEqual(NNumber.icao("N99999"), "adf7c7")
        XCTAssertEqual(NNumber.icao("n526dn"), NNumber.icao("N526DN"))
        XCTAssertNil(NNumber.icao("G-XLEA"))
        XCTAssertNil(NNumber.icao("N0123"))      // can't start with 0
        XCTAssertNil(NNumber.icao("NABC"))       // must start with a digit
        XCTAssertNil(NNumber.icao("N1234IO"))    // I and O aren't used
    }

    func testWatchEvents() {
        let on: Set = ["N1", "N2", "N3", "N4"]
        let prev: [String: WatchEvents.State] = ["N1": .ground, "N2": .airborne, "N3": .airborne, "N4": .gone]
        let now: [String: WatchEvents.State] = ["N1": .airborne, "N2": .ground, "N3": .gone, "N4": .airborne, "N5": .airborne]
        let e = WatchEvents.events(previous: prev, current: now, alertsOn: on.union(["N5"]))
        XCTAssertEqual(e.map { "\($0.registration) \($0.kind.rawValue)" }, ["N1 tookOff", "N2 landed", "N4 tookOff"])
        // Out of coverage is not a landing; first check of a new plane is silent; alerts off = silent.
        XCTAssertTrue(WatchEvents.events(previous: prev, current: now, alertsOn: []).isEmpty)
    }

    func testLearnAndNormalize() {
        var s = SavedPlane(registration: " n526dn ")
        XCTAssertEqual(s.registration, "N526DN")
        let a = Aircraft(hex: "a69f90", callsign: "DAL500", registration: "N526DN", typeCode: "A359", lat: 34, lon: -90, altitudeFt: 40000)
        s.learn(from: a)
        XCTAssertEqual(s.hex, "a69f90"); XCTAssertEqual(s.typeCode, "A359"); XCTAssertEqual(s.lastCallsign, "DAL500")
        let data = try! JSONEncoder().encode(s)
        XCTAssertEqual(try! JSONDecoder().decode(SavedPlane.self, from: data), s)
    }
}


final class MercatorTests: XCTestCase {
    /// The plane layer's hand-written projection must land exactly where MapKit puts the same coordinate.
    func testMatchesMapKit() {
        for (lat, lon) in [(0.0, 0.0), (33.6367, -84.4281), (51.47, -0.4543), (-33.94, 151.17), (64.1, -21.9), (84.9, 179.9), (-84.9, -179.9)] {
            let mine = Mercator.point(lat: lat, lon: lon)
            let mk = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            XCTAssertEqual(mine.x, mk.x, accuracy: 0.5)
            XCTAssertEqual(mine.y, mk.y, accuracy: 0.5)
        }
        XCTAssertEqual(Mercator.worldWidth, MKMapSize.world.width)
    }
}


final class RouteResolverTests: XCTestCase {
    static let catalog = Catalog.bundled()
    func ap(_ code: String) -> Airport { Self.catalog.airport(code: code)! }
    func fixture(_ n: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: RouteResolverTests.self).url(forResource: n, withExtension: "json")))
    }
    func route(_ o: String, _ d: String, mid: String? = nil) -> FlightRoute {
        FlightRoute(callsign: "TST1", iataFlight: nil, airlineName: nil, airlineICAO: nil, origin: ap(o), destination: ap(d),
                    midpoint: mid.map(ap))
    }

    /// The saved real path (Delta 757 N6701) starts on the ground at Atlanta.
    func testTakeoffFromRealPath() throws {
        let t = try XCTUnwrap(RouteResolver.takeoff(from: DetailDecoder.trace(try fixture("adsblol_trace")), airports: Self.catalog.airports))
        XCTAssertEqual(t.airport.iata, "ATL")
    }

    func testDecisions() {
        let atl = ap("ATL")
        let t = RouteResolver.Takeoff(airport: atl, time: Date())
        let overTN = Geo.Point(lat: 35.8, lon: -86.4)        // between ATL and ORD
        // Take-off matches the published origin and the plane heads for the destination: full route.
        XCTAssertEqual(RouteResolver.resolve(route: route("ATL", "ORD"), takeoff: t, pathChecked: true, plane: overTN, trackDeg: 330, onGround: false),
                       .confirmed(origin: atl, destination: ap("ORD"), source: .schedule))
        // Published route is another trip on the same flight number (11 of 12 real cases on 2026-11-27): show where it took off.
        if case .originOnly(let o, _)? = RouteResolver.resolve(route: route("DTW", "PHX"), takeoff: t, pathChecked: true, plane: overTN, trackDeg: 330, onGround: false) {
            XCTAssertEqual(o.iata, "ATL")
        } else { XCTFail("expected origin only") }
        // Same origin but flying away from the published destination (the return leg): origin only.
        if case .originOnly? = RouteResolver.resolve(route: route("ATL", "ORD"), takeoff: t, pathChecked: true, plane: overTN, trackDeg: 150, onGround: false) {} else {
            XCTFail("a plane flying away from the destination must not show it")
        }
        // Two-leg route, plane on the second leg.
        XCTAssertEqual(RouteResolver.resolve(route: route("MIA", "ORD", mid: "ATL"), takeoff: t, pathChecked: true, plane: overTN, trackDeg: 330, onGround: false),
                       .confirmed(origin: atl, destination: ap("ORD"), source: .schedule))
        // No take-off seen (arrived from the ocean): published route only if it fits position + heading.
        let nearLAX = Geo.Point(lat: 32.9, lon: -116.9)
        XCTAssertEqual(RouteResolver.resolve(route: route("PTY", "LAX"), takeoff: nil, pathChecked: true, plane: nearLAX, trackDeg: 315, onGround: false),
                       .plausible(origin: ap("PTY"), destination: ap("LAX"), source: .schedule))
        XCTAssertEqual(RouteResolver.resolve(route: route("SEA", "LAS"), takeoff: nil, pathChecked: true, plane: overTN, trackDeg: 20, onGround: false), .unknown)
        // Still waiting for the path and the route doesn't fit: show nothing yet (placeholder), never a wrong route.
        XCTAssertNil(RouteResolver.resolve(route: route("SEA", "LAS"), takeoff: nil, pathChecked: false, plane: overTN, trackDeg: 20, onGround: false))
    }

    func testLiveRouteBeatsWrongSchedule() {
        let atl = ap("ATL"), t = RouteResolver.Takeoff(airport: atl, time: Date())
        let overTN = Geo.Point(lat: 35.8, lon: -86.4)
        // Schedule says DTW-PHX (another trip); the plane's own messages say ATL-ORD and it took off at ATL.
        XCTAssertEqual(RouteResolver.resolve(route: route("DTW", "PHX"), live: (atl, ap("ORD")), takeoff: t, pathChecked: true,
                                             plane: overTN, trackDeg: 330, onGround: false),
                       .confirmed(origin: atl, destination: ap("ORD"), source: .aircraftMessages))
        // A stale live entry for the previous leg (ORD-ATL) must NOT be shown for a plane that took off at ATL.
        if case .originOnly? = RouteResolver.resolve(route: nil, live: (ap("ORD"), atl), takeoff: t, pathChecked: true,
                                                     plane: overTN, trackDeg: 330, onGround: false) {} else { XCTFail("previous leg shown") }
    }

    func testLandingAirport() {
        let cat = Self.catalog
        // 12 NM southwest of CLT, 3,500 ft, descending, pointed at the field: landing at CLT.
        let clt = ap("CLT")
        let p = Geo.destination(Geo.Point(lat: clt.lat, lon: clt.lon), bearingDeg: 225, distanceNM: 12)
        XCTAssertEqual(RouteResolver.landingAirport(plane: p, altitudeFt: 3_500, verticalRateFpm: -800, trackDeg: 45, onGround: false,
                                                    airports: cat.airports)?.iata, "CLT")
        // Same spot, climbing out: not landing.
        XCTAssertNil(RouteResolver.landingAirport(plane: p, altitudeFt: 3_500, verticalRateFpm: 1_500, trackDeg: 225, onGround: false, airports: cat.airports))
        // Cruising high overhead and descending gently: not an approach.
        XCTAssertNil(RouteResolver.landingAirport(plane: p, altitudeFt: 30_000, verticalRateFpm: -500, trackDeg: 45, onGround: false, airports: cat.airports))
        // An approach to CLT overrides nothing else: with take-off at ATL and no route, the card says ATL -> CLT.
        let t = RouteResolver.Takeoff(airport: ap("ATL"), time: Date())
        XCTAssertEqual(RouteResolver.resolve(route: nil, approach: clt, takeoff: t, pathChecked: true, plane: p, trackDeg: 45, onGround: false),
                       .confirmed(origin: ap("ATL"), destination: clt, source: .approach))
    }

    func testAirframesDecoderAndIndex() throws {
        let rows = AirframesDecoder.arrdep(try fixture("airframes_arrdep"))
        XCTAssertGreaterThan(rows.count, 10)
        XCTAssertTrue(rows.allSatisfy { $0.departure.count == 4 && $0.destination.count == 4 })
        XCTAssertTrue(rows.allSatisfy { $0.tail == $0.tail.uppercased() && !$0.tail.contains("-") })
        let idx = LiveRouteIndex(rows)
        let first = rows.first { !$0.tail.isEmpty }!
        XCTAssertEqual(idx.route(registration: first.tail, iataFlight: nil, near: Geo.Point(lat: 0, lon: 0))?.destination, first.destination)
        XCTAssertEqual(Self.catalog.iataFlight(forCallsign: "DAL0500"), "DL500")
    }
}
