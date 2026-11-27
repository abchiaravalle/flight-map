import Foundation
import MapKit
import QuartzCore
#if os(iOS)
import UIKit
typealias PlatformView = UIView
typealias PlatformColor = UIColor
#else
import AppKit
typealias PlatformView = NSView
typealias PlatformColor = NSColor
#endif

/// One plane on the map. MapKit positions its view in the same frame it draws the map, so planes never trail the
/// map while you drag or pinch (measured 2026-11-27: a layer drawn on top of the map trailed by ~1 frame, 5 pt
/// median / 40 pt worst on fast flings; MapKit-placed views stayed within 0.9 pt).
final class PlaneAnnotation: NSObject, MKAnnotation {
    let hex: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    init(hex: String, coordinate: CLLocationCoordinate2D) { self.hex = hex; self.coordinate = coordinate }
}

final class PlaneAnnotationView: MKAnnotationView {
    static let reuse = "plane"
    private let root = CALayer()
    private let icon = CALayer()
    private let label = CATextLayer()
    private let ring = CALayer()
    private var iconKey = ""
    private var labelText = ""
    private(set) var hex = ""

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        canShowCallout = false
        displayPriority = .required
        collisionMode = .none
        #if os(iOS)
        backgroundColor = .clear
        layer.addSublayer(root)
        #else
        wantsLayer = true
        layer?.addSublayer(root)
        root.isGeometryFlipped = true        // top-left origin inside the plane view, same as iOS
        #endif
        root.masksToBounds = false
        icon.contentsGravity = .resizeAspect
        ring.cornerRadius = 27
        ring.bounds = CGRect(x: 0, y: 0, width: 54, height: 54)
        ring.borderWidth = 2
        ring.borderColor = CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 0.95)
        ring.backgroundColor = CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 0.16)
        ring.isHidden = true
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 0.85; pulse.toValue = 1.1; pulse.duration = 1.1
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ring.add(pulse, forKey: "pulse")
        label.font = PlaneAnnotationView.labelFont
        label.fontSize = 10
        label.alignmentMode = .center
        label.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        label.backgroundColor = CGColor(srgbRed: 0.06, green: 0.08, blue: 0.12, alpha: 0.62)
        label.cornerRadius = 8
        label.borderColor = CGColor(gray: 1, alpha: 0.16)
        label.borderWidth = 0.5
        label.isHidden = true
        root.addSublayer(ring)
        root.addSublayer(icon)
        root.addSublayer(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    #if os(iOS)
    static let labelFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    #else
    static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    #endif

    override func prepareForReuse() {
        super.prepareForReuse()
        iconKey = ""; labelText = ""; label.isHidden = true; ring.isHidden = true
    }

    /// Everything about how this plane looks right now. Called only when something changed.
    func apply(hex: String, image: CGImage?, key: String, scale: CGFloat, pixelScale: CGFloat, rotationDeg: Double,
               label text: String?, selected: Bool, z: Float) {
        self.hex = hex
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if key != iconKey, let image {
            icon.contents = image
            icon.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale)
            iconKey = key
        }
        let side = max(22, icon.bounds.width * scale)
        if abs(bounds.width - side) > 0.5 {
            // Tap target = the plane itself. MapKit keeps the view centered on the coordinate when its size changes.
            #if os(iOS)
            bounds = CGRect(x: 0, y: 0, width: side, height: side)
            #else
            setFrameSize(NSSize(width: side, height: side))
            #endif
        }
        root.frame = CGRect(x: 0, y: 0, width: side, height: side)
        icon.position = CGPoint(x: side / 2, y: side / 2)
        icon.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(rotationDeg * .pi / 180)).scaledBy(x: scale, y: scale))
        ring.position = icon.position
        ring.isHidden = !selected
        if let text {
            if text != labelText {
                label.string = text
                let w = ceil((text as NSString).size(withAttributes: [.font: Self.labelFont]).width) + 10
                label.bounds = CGRect(x: 0, y: 0, width: w, height: 16)
                labelText = text
            }
            label.contentsScale = pixelScale
            label.position = CGPoint(x: side / 2, y: side / 2 + icon.bounds.height * scale / 2 + 10)
            label.isHidden = false
        } else {
            label.isHidden = true
        }
        CATransaction.commit()
        zPriority = MKAnnotationViewZPriority(rawValue: z)
    }
}

/// Keeps one PlaneAnnotation per plane near the screen, moves them as planes fly, and restyles their views.
/// Map pans and pinches need NO work here: MapKit moves the views itself.
@MainActor
final class PlaneLayer {
    unowned let map: MKMapView
    let model: AppModel
    private(set) var annotations: [String: PlaneAnnotation] = [:]
    private var lastStoreVersion = -1, lastFilterVersion = -1
    private var lastSelected: String?
    private var lastZoomBucket = -1
    private var nextDue: CFTimeInterval = 0
    private var lastFull: CFTimeInterval = 0
    private var labelled = Set<String>()
    private var lastLabelLayout: CFTimeInterval = 0
    private var widthCache: [String: CGFloat] = [:]
    var regionDirty = true

    init(map: MKMapView, model: AppModel) { self.map = map; self.model = model }

    private var pixelScale: CGFloat {
        #if os(iOS)
        return map.window?.screen.scale ?? 3
        #else
        return map.window?.backingScaleFactor ?? 2
        #endif
    }

    /// Zoom level (world = 256 pt wide at zoom 0).
    private var zoom: Double {
        let r = map.visibleMapRect
        guard r.size.width > 0 else { return 3 }
        return log2(Double(map.bounds.width) / r.size.width * MKMapSize.world.width / 256)
    }

    /// Called every display frame; does work only when due.
    func tick() {
        let now = CACurrentMediaTime()
        let zb = Int(zoom * 4)
        let changed = model.storeVersion != lastStoreVersion || model.filterVersion != lastFilterVersion
            || model.selectedHex != lastSelected || zb != lastZoomBucket || regionDirty
        guard changed || now >= nextDue else { return }
        let t0 = CACurrentMediaTime()
        update(now: now)
        Perf.shared.frame(costMs: (CACurrentMediaTime() - t0) * 1000)
    }

    private func update(now: CFTimeInterval) {
        let structural = model.storeVersion != lastStoreVersion || model.filterVersion != lastFilterVersion
            || regionDirty || now - lastFull > 2
        lastStoreVersion = model.storeVersion; lastFilterVersion = model.filterVersion
        let selectionChanged = model.selectedHex != lastSelected
        lastSelected = model.selectedHex
        let zNow = zoom
        let zoomChanged = Int(zNow * 4) != lastZoomBucket
        lastZoomBucket = Int(zNow * 4)
        regionDirty = false

        let date = Date()
        let all = model.store.aircraft
        let filter = model.settings.filter
        let selected = model.selectedHex
        let rect = map.visibleMapRect
        let box = PlaneLayer.box(of: rect).padded(0.3)
        let ptPerMapPt = Double(map.bounds.width) / max(rect.size.width, 1)

        // 1) Which planes should have a pin (near the screen and allowed by the filter).
        var wanted: [String: (Aircraft, Geo.Point)] = [:]
        if structural {
            for (hex, a) in all {
                if hex != selected {
                    if !box.contains(Geo.Point(lat: a.lat, lon: a.lon)) { continue }
                    if filter.isActive && !filter.allows(a) { continue }
                }
                wanted[hex] = (a, model.displayPosition(a, at: date))
            }
            var add: [PlaneAnnotation] = [], remove: [PlaneAnnotation] = []
            for (hex, ann) in annotations where wanted[hex] == nil { remove.append(ann) }
            for r in remove { annotations[r.hex] = nil }
            for (hex, (_, p)) in wanted where annotations[hex] == nil {
                let ann = PlaneAnnotation(hex: hex, coordinate: p.coordinate)
                annotations[hex] = ann; add.append(ann)
            }
            if !remove.isEmpty { map.removeAnnotations(remove) }
            if !add.isEmpty { map.addAnnotations(add) }
            lastFull = now
        } else {
            for (hex, _) in annotations { if let a = all[hex] { wanted[hex] = (a, model.displayPosition(a, at: date)) } }
        }

        // 2) Move pins to where each plane is now (skip moves under 0.3 pt: invisible, and saves MapKit work).
        let minMove = 0.3 / ptPerMapPt
        var fastestPtPerSec = 0.0
        var gliding = false
        for (hex, (a, p)) in wanted {
            guard let ann = annotations[hex] else { continue }
            let old = MKMapPoint(ann.coordinate), new = MKMapPoint(p.coordinate)
            if abs(old.x - new.x) > minMove || abs(old.y - new.y) > minMove { ann.coordinate = p.coordinate }
            if !a.onGround, let gs = a.groundSpeedKt, rect.contains(new) {
                fastestPtPerSec = max(fastestPtPerSec, gs * 1852 / 3600 * MKMapPointsPerMeterAtLatitude(p.lat) * ptPerMapPt)
            }
            if let c = model.corrections[hex] {
                let e = date.timeIntervalSince(c.start)
                if e >= 0, e < Motion.Correction.blend,
                   hypot(c.dLat, c.dLon) * 111_000 * MKMapPointsPerMeterAtLatitude(p.lat) * ptPerMapPt > 0.75 { gliding = true }
            }
        }

        // 3) Labels: chosen every half second, or at once when zoom/selection/data changes.
        let wantLabels = model.settings.showLabels && zNow >= 6.3
        if zoomChanged || selectionChanged || structural || now - lastLabelLayout > 0.5 {
            labelled = chooseLabels(wanted: wanted, zoom: zNow, show: wantLabels, selected: selected)
            lastLabelLayout = now
        }

        // 4) Restyle visible views (icon, size, heading, label, selection).
        let iconScale = CGFloat(min(1, max(0.4, 0.4 + (zNow - 3) * 0.1)))
        let groundScale = CGFloat(min(1, max(0.35, (zNow - 7) * 0.16)))
        let px = pixelScale
        for (hex, (a, _)) in wanted {
            guard let ann = annotations[hex], let v = map.view(for: ann) as? PlaneAnnotationView else { continue }
            style(v, hex: hex, a: a, date: date, selected: selected, iconScale: iconScale, groundScale: groundScale, px: px)
        }

        // 5) Next update when the fastest plane on screen has moved half a point (1/60 s .. 1 s).
        var interval = fastestPtPerSec > 0 ? min(1.0, max(1.0 / 60, 0.5 / fastestPtPerSec)) : 1.0
        if gliding { interval = min(interval, 1.0 / 30) }
        nextDue = now + interval
        Perf.shared.interval = interval
        Perf.shared.onScreen = wanted.count
        if model.debugLog, structural {
            let onMap = map.annotations.compactMap { $0 as? PlaneAnnotation }
            let distinct = Set(onMap.map(\.hex)).count
            print("FMANN pinsOnMap=\(onMap.count) distinctPlanes=\(distinct) tracked=\(annotations.count) store=\(all.count)")
        }
    }

    func style(_ v: PlaneAnnotationView, hex: String, a: Aircraft, date: Date, selected: String?,
               iconScale: CGFloat? = nil, groundScale: CGFloat? = nil, px: CGFloat? = nil) {
        let zNow = zoom
        let iconScale = iconScale ?? CGFloat(min(1, max(0.4, 0.4 + (zNow - 3) * 0.1)))
        let groundScale = groundScale ?? CGFloat(min(1, max(0.35, (zNow - 7) * 0.16)))
        let px = px ?? pixelScale
        let kind = a.kind
        let alt = Motion.predictedAltitude(a, at: date)
        let band = AltitudePalette.band(altitudeFt: alt, onGround: a.onGround)
        let state: PlaneImageCache.State = hex == AppModel.lagMarkerHex ? .marker : hex == selected ? .selected
            : (a.emergencyKind != nil ? .emergency : (selected != nil ? .dimmed : .normal))
        let key = "\(kind.rawValue)-\(band)-\(state.rawValue)"
        let img = PlaneImageCache.shared.image(kind: kind, band: band, state: state, scale: px)
        let s = hex == selected ? max(iconScale, 0.85) : iconScale * (a.onGround ? groundScale : 1)
        let z: Float = state == .selected ? 1000 : state == .emergency ? 900 : (a.onGround ? 100 : 200 + Float(band))
        let text = labelled.contains(hex) ? labelString(a, alt: alt) : nil
        v.apply(hex: hex, image: img, key: key, scale: s, pixelScale: px, rotationDeg: a.trackDeg ?? 0,
                label: text, selected: hex == selected, z: z)
    }

    private func labelString(_ a: Aircraft, alt: Int?) -> String {
        let s = model.settings.units.altitudeShort(alt, onGround: a.onGround)
        return s.isEmpty ? a.title : "\(a.title)  \(s)"
    }

    private func labelWidth(_ t: String) -> CGFloat {
        if let w = widthCache[t] { return w }
        let w = (t as NSString).size(withAttributes: [.font: PlaneAnnotationView.labelFont]).width + 10
        if widthCache.count > 4000 { widthCache.removeAll(keepingCapacity: true) }
        widthCache[t] = w
        return w
    }

    /// Screen point (top-left origin on both platforms).
    private func screenPoint(_ c: CLLocationCoordinate2D) -> CGPoint {
        let p = map.convert(c, toPointTo: map)
        #if os(macOS)
        return map.isFlipped ? p : CGPoint(x: p.x, y: map.bounds.height - p.y)
        #else
        return p
        #endif
    }

    /// Label priority: selected, emergencies, then nearest the middle; labels never cover each other or a plane.
    private func chooseLabels(wanted: [String: (Aircraft, Geo.Point)], zoom: Double, show: Bool, selected: String?) -> Set<String> {
        var out = Set<String>()
        if let s = selected, wanted[s] != nil { out.insert(s) }
        guard show else { return out }
        let maxLabels = zoom >= 9 ? 60 : (zoom >= 7.5 ? 30 : 16)
        let w = map.bounds.width, h = map.bounds.height
        let screen = CGRect(x: 0, y: 0, width: w, height: h)
        let iconScale = CGFloat(min(1, max(0.4, 0.4 + (zoom - 3) * 0.1)))
        var pts: [(String, Aircraft, CGPoint)] = []
        for (hex, (a, p)) in wanted {
            let pt = screenPoint(p.coordinate)
            if screen.contains(pt) { pts.append((hex, a, pt)) }
        }
        let icons = pts.map { hex, a, pt -> (String, CGRect) in
            let half = PlaneShapes.size(for: a.kind) * iconScale * 0.42
            return (hex, CGRect(x: pt.x - half, y: pt.y - half, width: half * 2, height: half * 2))
        }
        let mid = CGPoint(x: w / 2, y: h / 2)
        pts.sort { a, b in
            let pa = a.0 == selected ? 0 : (a.1.emergencyKind != nil ? 1 : 2)
            let pb = b.0 == selected ? 0 : (b.1.emergencyKind != nil ? 1 : 2)
            if pa != pb { return pa < pb }
            return hypot(a.2.x - mid.x, a.2.y - mid.y) < hypot(b.2.x - mid.x, b.2.y - mid.y)
        }
        var placed: [CGRect] = []
        let date = Date()
        for (hex, a, pt) in pts where placed.count < maxLabels {
            if a.onGround && zoom < 10 && hex != selected { continue }
            let width = labelWidth(labelString(a, alt: Motion.predictedAltitude(a, at: date)))
            let half = PlaneShapes.size(for: a.kind) * iconScale / 2
            let r = CGRect(x: pt.x - width / 2, y: pt.y + half + 2, width: width, height: 16).insetBy(dx: -3, dy: -2)
            if hex != selected, placed.contains(where: { $0.intersects(r) }) || icons.contains(where: { $0.0 != hex && $0.1.intersects(r) }) { continue }
            placed.append(r); out.insert(hex)
        }
        return out
    }

    /// Nearest plane to a screen point (top-left origin), within `radius` points.
    func plane(near tap: CGPoint, radius: CGFloat = 26) -> String? {
        var best: (String, CGFloat)?
        let screen = map.bounds.insetBy(dx: -radius, dy: -radius)
        for (hex, ann) in annotations {
            let pt = screenPoint(ann.coordinate)
            guard screen.contains(pt) else { continue }
            let d = hypot(pt.x - tap.x, pt.y - tap.y)
            if d < radius, best == nil || d < best!.1 { best = (hex, d) }
        }
        return best?.0
    }

    func screenPoint(ofPlane hex: String) -> CGPoint? { annotations[hex].map { screenPoint($0.coordinate) } }
    func screenPointOf(_ c: CLLocationCoordinate2D) -> CGPoint { screenPoint(c) }

    static func box(of r: MKMapRect) -> GeoBox {
        let nw = MKMapPoint(x: r.minX, y: r.minY).coordinate, se = MKMapPoint(x: r.maxX, y: r.maxY).coordinate
        if r.size.width >= MKMapSize.world.width * 0.98 { return GeoBox(south: se.latitude, west: -180, north: nw.latitude, east: 180) }
        return GeoBox(south: se.latitude, west: nw.longitude, north: nw.latitude, east: se.longitude)
    }
}
