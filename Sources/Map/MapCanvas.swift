import SwiftUI
import MapKit

/// Public rain radar tiles (RainViewer, free; their free tier stops at zoom 7, so deeper tiles are cut from the
/// zoom-7 parent and scaled up, which keeps radar on screen at any zoom).
final class RadarOverlay: MKTileOverlay {
    let path: String
    private static let cache = NSCache<NSString, CGImage>()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpAdditionalHeaders = ["User-Agent": FeedClient.userAgent]
        c.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20)
        return URLSession(configuration: c)
    }()
    static let maxSourceZ = 7

    init(host: String, path: String) {
        self.path = host + path
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = 1
        maximumZ = 18
    }

    func url(z: Int, x: Int, y: Int) -> URL { URL(string: "\(path)/256/\(z)/\(x)/\(y)/2/1_1.png")! }

    override func loadTile(at p: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        let z = min(p.z, Self.maxSourceZ)
        let shift = p.z - z
        let px = p.x >> shift, py = p.y >> shift
        let src = url(z: z, x: px, y: py)
        let done: @Sendable (CGImage?) -> Void = { img in
            guard let img else { return result(nil, nil) }
            if shift == 0 { return result(Self.png(img), nil) }
            let n = 1 << shift
            let sub = CGFloat(img.width) / CGFloat(n)
            let rect = CGRect(x: CGFloat(p.x - (px << shift)) * sub, y: CGFloat(p.y - (py << shift)) * sub, width: sub, height: sub)
            guard let crop = img.cropping(to: rect.integral),
                  let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return result(nil, nil) }
            ctx.interpolationQuality = .high
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            result(ctx.makeImage().flatMap(Self.png), nil)
        }
        if let c = Self.cache.object(forKey: src.absoluteString as NSString) { return done(c) }
        Self.session.dataTask(with: src) { data, _, _ in
            guard let data, let s = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return done(nil) }
            Self.cache.setObject(img, forKey: src.absoluteString as NSString)
            done(img)
        }.resume()
    }

    static func png(_ img: CGImage) -> Data? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? d as Data : nil
    }

    /// Newest radar frame from RainViewer's public index.
    static func latest() async -> (host: String, path: String)? {
        guard let (d, _) = try? await session.data(from: URL(string: "https://api.rainviewer.com/public/weather-maps.json")!),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let host = o["host"] as? String,
              let past = (o["radar"] as? [String: Any])?["past"] as? [[String: Any]],
              let path = past.last?["path"] as? String else { return nil }
        return (host, path)
    }
}

final class TrailPolyline: MKPolyline { var colors: [PlatformColor] = []; var locations: [CGFloat] = [] }
final class RoutePolyline: MKPolyline {}

final class AirportAnnotation: NSObject, MKAnnotation {
    let airport: Airport
    let coordinate: CLLocationCoordinate2D
    init(_ a: Airport) { airport = a; coordinate = CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon) }
    var title: String? { airport.code }
}

/// Small glass dot + code for an airport.
final class AirportPinView: MKAnnotationView {
    static let reuse = "airport"
    private let dot = CALayer(), text = CATextLayer()
    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 30)
        #if os(macOS)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        #endif
        dot.frame = CGRect(x: 18, y: 2, width: 8, height: 8)
        dot.cornerRadius = 4
        dot.backgroundColor = CGColor(gray: 1, alpha: 0.9)
        dot.borderColor = CGColor(gray: 0, alpha: 0.45)
        dot.borderWidth = 1
        text.frame = CGRect(x: 0, y: 12, width: 44, height: 14)
        text.fontSize = 9.5
        text.font = CTFontCreateWithName("SFUI-Bold" as CFString, 9.5, nil)
        text.alignmentMode = .center
        text.foregroundColor = CGColor(gray: 1, alpha: 0.92)
        text.shadowOpacity = 0.9; text.shadowRadius = 1.5; text.shadowOffset = .zero
        #if os(iOS)
        text.contentsScale = 3
        layer.addSublayer(dot); layer.addSublayer(text)
        #else
        text.contentsScale = 2
        layer?.addSublayer(dot); layer?.addSublayer(text)
        #endif
        displayPriority = .defaultLow
        collisionMode = .circle
        centerOffset = CGPoint(x: 0, y: 9)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ a: Airport, selected: Bool) {
        text.string = a.code
        dot.backgroundColor = selected ? CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 1) : CGColor(gray: 1, alpha: a.isMajor ? 0.95 : 0.7)
        displayPriority = a.isMajor ? .defaultHigh : .defaultLow
    }
}

#if os(iOS)
typealias RepresentableBase = UIViewRepresentable
#else
typealias RepresentableBase = NSViewRepresentable
#endif

struct MapCanvas: RepresentableBase {
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    #if os(iOS)
    func makeUIView(context: Context) -> UIView { context.coordinator.build() }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.update() }
    #else
    func makeNSView(context: Context) -> NSView { context.coordinator.build() }
    func updateNSView(_ v: NSView, context: Context) { context.coordinator.update() }
    #endif

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        let model: AppModel
        let map = MKMapView()
        private(set) lazy var planes = PlaneLayer(map: map, model: model)
        private var frameTimer: AnyObject?
        private var lastCenterID: UUID?
        private var look: MapLook?
        private var radar: RadarOverlay?
        private var radarOn = false
        private var radarLoadedAt = Date.distantPast
        private var trail: TrailPolyline?
        private var route: RoutePolyline?
        private var routeBehind: RoutePolyline?
        private var lastRouteVersion = -1
        private var trailKey = ""
        private var airportsShown: [String: AirportAnnotation] = [:]
        private var timer: Timer?

        init(model: AppModel) { self.model = model }

        func build() -> PlatformView {
            let container = PlatformView()
            map.delegate = self
            map.isRotateEnabled = false
            map.isPitchEnabled = false
            map.showsCompass = false
            map.pointOfInterestFilter = .excludingAll
            map.showsUserLocation = true
            #if os(iOS)
            map.showsScale = false
            #else
            map.showsZoomControls = false
            map.showsPitchControl = false
            #endif
            map.translatesAutoresizingMaskIntoConstraints = false
            map.register(AirportPinView.self, forAnnotationViewWithReuseIdentifier: AirportPinView.reuse)
            map.register(PlaneAnnotationView.self, forAnnotationViewWithReuseIdentifier: PlaneAnnotationView.reuse)
            container.addSubview(map)
            NSLayoutConstraint.activate([
                map.leadingAnchor.constraint(equalTo: container.leadingAnchor), map.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                map.topAnchor.constraint(equalTo: container.topAnchor), map.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
            startFrames()
            let b = model.visibleBox
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: b.center.lat, longitude: b.center.lon),
                                             span: MKCoordinateSpan(latitudeDelta: min(b.latSpan, 150), longitudeDelta: min(b.lonSpan, 300))), animated: false)
            #if os(iOS)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            map.addGestureRecognizer(tap)
            #else
            let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
            click.delaysPrimaryMouseButtonEvents = false
            map.addGestureRecognizer(click)
            #endif
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.slowUpdate() }
            }
            applyLook()
            if model.lagTest {
                // ~40 pt across at the starting zoom; MapKit draws it with the map itself.
                let c = MKCircle(center: AppModel.lagMarker.coordinate, radius: 2600)
                c.title = "lagRing"
                map.addOverlay(c, level: .aboveLabels)
                // Second marker, a pure-yellow dot placed by MapKit itself as an annotation view (comparison).
                let ann = MKPointAnnotation()
                ann.coordinate = AppModel.lagMarker.coordinate
                ann.subtitle = "lagAnn"
                map.addAnnotation(ann)
            }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "testPan") { startTestPan() }
            #endif
            return container
        }

        private var lastSelectedHex: String?

        func update() {
            Perf.shared.mapUpdates += 1
            if look != model.settings.look { applyLook() }
            if model.selectedHex != lastSelectedHex {
                lastSelectedHex = model.selectedHex
                // After the card has animated in (0.35 s), slide the map so the plane sits clear of it.
                if model.selectedHex != nil {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        self.keepSelectionVisible()
                    }
                }
            }
            if let req = model.centerRequest, req.id != lastCenterID {
                lastCenterID = req.id
                if let span = req.spanDeg {
                    map.setRegion(MKCoordinateRegion(center: req.center, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)), animated: true)
                } else {
                    map.setCenter(req.center, animated: true)
                }
            }
            if radarOn != model.settings.showRadar { radarOn = model.settings.showRadar; refreshRadar(force: true) }
            slowUpdate()
        }

        #if DEBUG
        /// Speed test: drag the map sideways at a steady speed for 6 s (like a finger pan), then pinch-zoom in.
        private func startTestPan() {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                print("FMPERF --- pan start")
                let start = Date()
                while Date().timeIntervalSince(start) < 6 {
                    var c = map.centerCoordinate
                    c.longitude += map.region.span.longitudeDelta * 0.004
                    map.setCenter(c, animated: false)
                    try? await Task.sleep(for: .milliseconds(16))
                }
                print("FMPERF --- zoom start")
                let z = Date()
                while Date().timeIntervalSince(z) < 3 {
                    var r = map.region
                    r.span.latitudeDelta *= 0.985; r.span.longitudeDelta *= 0.985
                    map.setRegion(r, animated: false)
                    try? await Task.sleep(for: .milliseconds(16))
                }
                print("FMPERF --- moves done")
            }
        }
        #endif

        /// Every display frame: planes, plus the selected flight's lines the moment its route/path arrives.
        func frame() {
            planes.tick()
            if model.routeVersion != lastRouteVersion || model.selectedHex != lastTrailHex {
                lastRouteVersion = model.routeVersion
                lastTrailHex = model.selectedHex
                updateTrail()
            }
        }
        private var lastTrailHex: String?

        /// Drives plane movement. iOS: a display link; Mac: a 60 Hz main-loop timer (a Mac display link stalls in
        /// windows that are behind other windows).
        private func startFrames() {
            #if os(iOS)
            let l = CADisplayLink(target: FrameProxy(self), selector: #selector(FrameProxy.tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            frameTimer = l
            #else
            let t = Timer(timeInterval: 1.0 / 60, target: FrameProxy(self), selector: #selector(FrameProxy.tick), userInfo: nil, repeats: true)
            RunLoop.main.add(t, forMode: .common)
            frameTimer = t
            #endif
        }

        private final class FrameProxy: NSObject {
            weak var owner: Coordinator?
            init(_ o: Coordinator) { owner = o }
            @objc func tick() { MainActor.assumeIsolated { owner?.frame() } }
        }

        /// After a tap, slide the map so the plane sits in the open part of the screen: above the bottom card on a
        /// phone, right of the side panel on iPad/Mac. Doesn't move the map if the plane is already clear.
        private func keepSelectionVisible() {
            guard let hex = model.selectedHex, let a = model.store.aircraft[hex] else { return }
            let pt = planes.screenPoint(ofPlane: hex) ?? planes.screenPointOf(model.displayPosition(a, at: Date()).coordinate)
            let w = map.bounds.width, h = map.bounds.height
            let wide = w >= 700
            let safe = wide ? CGRect(x: 430, y: 90, width: max(100, w - 520), height: h - 180)
                            : CGRect(x: 50, y: 210, width: w - 130, height: max(80, h * 0.42 - 210))
            guard !safe.contains(pt) else { return }
            let target = CGPoint(x: safe.midX, y: safe.midY)
            let screenCenter = CGPoint(x: w / 2 + (pt.x - target.x), y: h / 2 + (pt.y - target.y))
            #if os(macOS)
            let c = map.convert(CGPoint(x: screenCenter.x, y: h - screenCenter.y), toCoordinateFrom: map)
            #else
            let c = map.convert(screenCenter, toCoordinateFrom: map)
            #endif
            if CLLocationCoordinate2DIsValid(c) { map.setCenter(c, animated: true) }
        }

        private func applyLook() {
            look = model.settings.look
            switch model.settings.look {
            case .satellite:
                map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
            default:
                let c = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                c.pointOfInterestFilter = .excludingAll
                c.showsTraffic = false
                map.preferredConfiguration = c
            }
            #if os(iOS)
            switch model.settings.look {
            case .dark, .satellite: map.overrideUserInterfaceStyle = .dark
            case .light: map.overrideUserInterfaceStyle = .light
            case .system: map.overrideUserInterfaceStyle = .unspecified
            }
            #else
            switch model.settings.look {
            case .dark, .satellite: map.appearance = NSAppearance(named: .darkAqua)
            case .light: map.appearance = NSAppearance(named: .aqua)
            case .system: map.appearance = nil
            }
            #endif
        }

        /// Trails, route line, airports, radar refresh: things that change every few seconds, not every frame.
        private func slowUpdate() {
            let t0 = CACurrentMediaTime()
            defer { Perf.shared.slowUpdates += 1; Perf.shared.slowUpdateMs += (CACurrentMediaTime() - t0) * 1000 }
            updateTrail()
            updateAirports()
            if radarOn, Date().timeIntervalSince(radarLoadedAt) > 600 { refreshRadar(force: false) }
        }

        private func refreshRadar(force: Bool) {
            if !radarOn { if let r = radar { map.removeOverlay(r); radar = nil }; return }
            radarLoadedAt = Date()
            Task { @MainActor in
                guard let (host, path) = await RadarOverlay.latest(), self.radarOn else { return }
                if let r = self.radar, r.path == host + path, !force { return }
                let new = RadarOverlay(host: host, path: path)
                self.map.insertOverlay(new, at: 0, level: .aboveRoads)
                if let old = self.radar { self.map.removeOverlay(old) }
                self.radar = new
            }
        }

        private func updateTrail() {
            guard let hex = model.selectedHex else { if trail != nil || route != nil { clearTrail() }; return }
            let pts = model.trail(for: hex)
            let d = model.selectedDetails
            let key = "\(hex)-\(pts.count)-\(d?.route?.destination?.icao ?? "")-\(d?.route?.origin?.icao ?? "")-\(d?.routeLooksWrong ?? false)"
            if key == trailKey { return }
            trailKey = key
            clearTrail(keepKey: true)
            if model.settings.showTrail, pts.count >= 2 {
                var coords = pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                if let a = model.store.aircraft[hex] { coords.append(a.coordinate) }
                let t = TrailPolyline(coordinates: coords, count: coords.count)
                t.colors = pts.map { p in
                    let c = AltitudePalette.color(altitudeFt: p.altitudeFt, onGround: p.onGround)
                    return PlatformColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
                }
                if let last = t.colors.last { t.colors.append(last) }
                t.locations = (0..<t.colors.count).map { CGFloat($0) / CGFloat(max(1, t.colors.count - 1)) }
                map.addOverlay(t, level: .aboveRoads)
                trail = t
            }
            if let a = model.store.aircraft[hex], let dest = d?.route?.destination, d?.routeLooksWrong == false, !a.onGround {
                let here = Geo.Point(lat: a.lat, lon: a.lon)
                // Dotted line ahead to the destination. Until the flown path arrives, a faint line back to the
                // origin too, so the whole route shows the moment the route is known.
                let ahead = Geo.greatCircle(here, Geo.Point(lat: dest.lat, lon: dest.lon), segments: 48)
                var coords = ahead.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                let r = RoutePolyline(coordinates: &coords, count: coords.count)
                map.addOverlay(r, level: .aboveRoads)
                route = r
                if pts.count < 2, let o = d?.route?.origin {
                    var back = Geo.greatCircle(Geo.Point(lat: o.lat, lon: o.lon), here, segments: 48).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    let b = RoutePolyline(coordinates: &back, count: back.count)
                    b.title = "behind"
                    map.addOverlay(b, level: .aboveRoads)
                    routeBehind = b
                }
            }
        }

        private func clearTrail(keepKey: Bool = false) {
            if let t = trail { map.removeOverlay(t); trail = nil }
            if let r = route { map.removeOverlay(r); route = nil }
            if let b = routeBehind { map.removeOverlay(b); routeBehind = nil }
            if !keepKey { trailKey = "" }
        }

        private var airportsKey = ""
        private func updateAirports() {
            let r = map.visibleMapRect
            let key = String(format: "%.0f,%.0f,%.0f,%@,%d", r.origin.x / 2000, r.origin.y / 2000, log2(r.size.width) * 4,
                             model.selectedAirport?.icao ?? "", model.settings.showAirports ? 1 : 0)
            if key == airportsKey { return }
            airportsKey = key
            guard model.settings.showAirports else {
                if !airportsShown.isEmpty { map.removeAnnotations(Array(airportsShown.values)); airportsShown = [:] }
                return
            }
            let span = map.region.span.latitudeDelta
            let box = model.visibleBox.padded(0.1)
            let majorOnly = span > 7
            var want: [String: Airport] = [:]
            if span < 45 {
                let list = model.catalog.airports.filter { (!majorOnly || $0.isMajor) && box.contains(Geo.Point(lat: $0.lat, lon: $0.lon)) }
                let c = box.center
                for a in list.sorted(by: { ($0.isMajor ? 0 : 1, Geo.distanceNM(c, .init(lat: $0.lat, lon: $0.lon))) < ($1.isMajor ? 0 : 1, Geo.distanceNM(c, .init(lat: $1.lat, lon: $1.lon))) }).prefix(120) {
                    want[a.icao] = a
                }
            }
            if let s = model.selectedAirport { want[s.icao] = s }
            let remove = airportsShown.filter { want[$0.key] == nil }
            if !remove.isEmpty { map.removeAnnotations(Array(remove.values)); remove.keys.forEach { airportsShown[$0] = nil } }
            let add = want.filter { airportsShown[$0.key] == nil }.map { AirportAnnotation($0.value) }
            if !add.isEmpty { map.addAnnotations(add); add.forEach { airportsShown[$0.airport.icao] = $0 } }
            for (icao, ann) in airportsShown {
                (map.view(for: ann) as? AirportPinView)?.configure(ann.airport, selected: model.selectedAirport?.icao == icao)
            }
        }

        // MARK: taps

        #if os(iOS)
        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: map)
            handleTap(at: p, hit: map.hitTest(p, with: nil))
        }
        #else
        @objc func clicked(_ g: NSClickGestureRecognizer) {
            let pm = g.location(in: map)
            let p = map.isFlipped ? pm : CGPoint(x: pm.x, y: map.bounds.height - pm.y)
            handleTap(at: p, hit: map.hitTest(pm))
        }
        #endif

        /// Plane and airport pins handle their own taps (didSelect). A tap near a small plane still picks it;
        /// a tap on empty map clears the selection.
        private func handleTap(at p: CGPoint, hit: PlatformView?) {
            var v = hit
            while let x = v { if x is PlaneAnnotationView || x is AirportPinView { return }; v = x.superview }
            if let hex = planes.plane(near: p) { model.select(hex); return }
            if model.selectedHex != nil || model.selectedAirport != nil { model.select(nil) }
        }

        // MARK: MKMapViewDelegate

        nonisolated func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            MainActor.assumeIsolated { regionChanged() }
        }
        #if os(iOS)
        nonisolated func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            // Zoom changes restyle planes (size, labels); plain pans need nothing, MapKit moves the pins.
            MainActor.assumeIsolated { planes.tick() }
        }
        #endif

        private func regionChanged() {
            let r = map.region
            let box = GeoBox(center: Geo.Point(lat: r.center.latitude, lon: r.center.longitude),
                             latSpan: r.span.latitudeDelta, lonSpan: r.span.longitudeDelta)
            model.viewChanged(box)
            planes.regionDirty = true
            planes.tick()
            updateAirports()
        }

        nonisolated func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            MainActor.assumeIsolated {
                if let c = userLocation.location?.coordinate, CLLocationCoordinate2DIsValid(c), abs(c.latitude) > 0.0001 { model.userLocation = c }
            }
        }

        nonisolated func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            MainActor.assumeIsolated {
                if let p = annotation as? MKPointAnnotation, p.subtitle == "lagAnn" {
                    // Hollow pure-yellow ring, 70 pt across: wider than the plane, so the plane never hides it.
                    let v = MKAnnotationView(annotation: p, reuseIdentifier: "lagAnn")
                    v.frame = CGRect(x: 0, y: 0, width: 70, height: 70)
                    #if os(iOS)
                    v.backgroundColor = .clear
                    v.layer.cornerRadius = 35
                    v.layer.borderWidth = 4
                    v.layer.borderColor = UIColor(red: 1, green: 1, blue: 0, alpha: 1).cgColor
                    #endif
                    v.zPriority = .min
                    v.canShowCallout = false
                    v.displayPriority = .required
                    v.collisionMode = .none
                    return v
                }
                if let pa = annotation as? PlaneAnnotation {
                    let v = mapView.dequeueReusableAnnotationView(withIdentifier: PlaneAnnotationView.reuse, for: pa) as! PlaneAnnotationView
                    if let a = model.store.aircraft[pa.hex] { planes.style(v, hex: pa.hex, a: a, date: Date(), selected: model.selectedHex) }
                    return v
                }
                guard let a = annotation as? AirportAnnotation else { return nil }
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: AirportPinView.reuse, for: a) as! AirportPinView
                v.configure(a.airport, selected: model.selectedAirport?.icao == a.airport.icao)
                return v
            }
        }

        nonisolated func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            MainActor.assumeIsolated {
                guard let annotation = view.annotation else { return }
                if let a = annotation as? AirportAnnotation { model.selectAirport(a.airport) }
                if let p = annotation as? PlaneAnnotation { model.select(p.hex) }
                mapView.deselectAnnotation(annotation, animated: false)
            }
        }

        nonisolated func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            MainActor.assumeIsolated {
                if let t = overlay as? RadarOverlay {
                    let r = MKTileOverlayRenderer(tileOverlay: t); r.alpha = 0.62; return r
                }
                if let t = overlay as? TrailPolyline {
                    let r = MKGradientPolylineRenderer(polyline: t)
                    r.setColors(t.colors, locations: t.locations)
                    r.lineWidth = 3.5; r.lineCap = .round; r.lineJoin = .round
                    return r
                }
                if let c = overlay as? MKCircle, c.title == "lagRing" {
                    let r = MKCircleRenderer(circle: c)
                    r.strokeColor = PlatformColor(red: 1, green: 0, blue: 1, alpha: 1)
                    r.fillColor = .clear
                    r.lineWidth = 3
                    return r
                }
                if let rt = overlay as? RoutePolyline {
                    let r = MKPolylineRenderer(polyline: rt)
                    r.strokeColor = PlatformColor(white: 1, alpha: rt.title == "behind" ? 0.3 : 0.55)
                    r.lineWidth = 2; r.lineDashPattern = [2, 6]; r.lineCap = .round
                    return r
                }
                return MKOverlayRenderer(overlay: overlay)
            }
        }
    }
}
