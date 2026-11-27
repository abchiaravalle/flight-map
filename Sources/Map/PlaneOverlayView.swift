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

/// Draws every plane as a CALayer above the map and moves them each frame (dead reckoning), so planes glide
/// continuously instead of hopping once a second. Annotations can't do this smoothly for thousands of planes.
final class PlaneOverlayView: PlatformView {
    weak var map: MKMapView?
    var model: AppModel?
    private var layersByHex: [String: CALayer] = [:]
    private var labelsByHex: [String: CATextLayer] = [:]
    private var labelText: [String: String] = [:]
    private var iconKey: [String: String] = [:]
    /// Where each plane was drawn last frame (view coordinates, top-left origin) for tap hit-testing.
    private(set) var drawnAt: [String: CGPoint] = [:]
    private let planesRoot = CALayer()
    /// Soft pulsing ring under the selected plane so it stands out in a crowd.
    private lazy var selectionRing: CALayer = {
        let r = CALayer()
        r.bounds = CGRect(x: 0, y: 0, width: 54, height: 54)
        r.cornerRadius = 27
        r.borderWidth = 2
        r.borderColor = CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 0.9)
        r.backgroundColor = CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 0.16)
        r.zPosition = 999
        r.isHidden = true
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 0.85; pulse.toValue = 1.1; pulse.duration = 1.1
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        r.add(pulse, forKey: "pulse")
        planesRoot.addSublayer(r)
        return r
    }()
    private var layerPool: [CALayer] = []
    private var lastLabelled = Set<String>()
    private var lastLabelLayout: CFTimeInterval = 0
    private var labelSelected: String?
    private var widthCache: [String: CGFloat] = [:]

    private func labelWidth(_ text: String) -> CGFloat {
        if let w = widthCache[text] { return w }
        let w = (text as NSString).size(withAttributes: [.font: Self.labelFont]).width + 10
        if widthCache.count > 4000 { widthCache.removeAll(keepingCapacity: true) }
        widthCache[text] = w
        return w
    }

    #if os(iOS)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(planesRoot)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startLink() } else { stopLink() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        planesRoot.frame = bounds
    }
    #else
    override init(frame: CGRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true      // top-left origin, same as iOS
        layer = root
        wantsLayer = true
        root.addSublayer(planesRoot)
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the map
    /// A Mac display link belongs to a screen, so it can only start once the view is in a window
    /// (started earlier, it never fires). Restart it when the window moves to another display.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopLink()
        if window != nil { startLink() }
    }
    override func layout() {
        super.layout()
        planesRoot.frame = bounds
    }
    #endif
    required init?(coder: NSCoder) { fatalError() }

    private var scale: CGFloat {
        #if os(iOS)
        return window?.screen.scale ?? 3
        #else
        return window?.backingScaleFactor ?? 2
        #endif
    }

    #if os(iOS)
    private var link: CADisplayLink?
    func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: LinkProxy(self), selector: #selector(LinkProxy.tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stopLink() { link?.invalidate(); link = nil }
    #else
    /// Mac: a plain 60 Hz main-run-loop timer. NSView.displayLink only fires while its window is actually on a
    /// screen that is refreshing, so it stalled in background/occluded windows.
    private var timer: Timer?
    func startLink() {
        guard timer == nil else { return }
        let proxy = LinkProxy(self)
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in proxy.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stopLink() { timer?.invalidate(); timer = nil }
    #endif

    private final class LinkProxy: NSObject {
        weak var owner: PlaneOverlayView?
        init(_ o: PlaneOverlayView) { owner = o }
        @objc func tick() { MainActor.assumeIsolated { owner?.tick() } }
    }

    // MARK: frame scheduling
    // Only redraw when something changed on screen: the map moved, new data landed, the selection changed, or a
    // plane has moved far enough (half a point) to see. Zoomed out, planes crawl a fraction of a point per second,
    // so that's about one redraw a second instead of 60.
    private var lastRect = MKMapRect.null
    private var nextDue: CFTimeInterval = 0
    private var lastRenderAt: CFTimeInterval = 0
    private var lastFullAt: CFTimeInterval = 0
    private var lastStoreVersion = -1
    private var lastSelected: String?
    private var lastFilterVersion = -1
    private var settleUntil: CFTimeInterval = 0
    /// Map rect + scale the plane layers were last laid out for (pans between full layouts just shift the root).
    private var layoutOrigin = (x: 0.0, y: 0.0, sx: 0.0)

    func tick() {
        guard let model, let map else { return }
        let now = CACurrentMediaTime()
        let r = map.visibleMapRect
        let moved = !MKMapRectEqualToRect(r, lastRect)
        let dataChanged = model.storeVersion != lastStoreVersion || model.selectedHex != lastSelected
            || model.filterVersion != lastFilterVersion
        // New data only needs smooth frames while a visible correction is still gliding (set by render below).
        guard moved || dataChanged || now >= nextDue || now < settleUntil else { return }
        if now - lastRenderAt < 0.004 { return }    // the map's own callback already drew this frame
        render(mapMoving: moved)
    }

    /// Called from the map's own per-frame callback while it pans/zooms, so planes move in step with the map.
    func mapMoved() { render(mapMoving: true) }

    private func setLinkRate(fast: Bool) {
        #if os(iOS)
        let r = fast ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120) : CAFrameRateRange(minimum: 10, maximum: 60, preferred: 30)
        if link?.preferredFrameRateRange != r { link?.preferredFrameRateRange = r }
        #endif
    }

    // MARK: projection

    /// Linear map from MKMapPoint space to this view, rebuilt each frame from two corner conversions
    /// (exact for a north-up, flat map, which is how this app shows it).
    private struct Projection {
        var originX: Double, originY: Double, sx: Double, sy: Double, worldW: Double, w: Double
        /// Web Mercator by hand (same numbers as MKMapPoint, measured identical to 1e-6 pt; ~10x cheaper per plane).
        func point(lat: Double, lon: Double) -> CGPoint {
            let s = sin(min(max(lat, -85.05112878), 85.05112878) * .pi / 180)
            var x = (lon + 180) / 360 * worldW
            let y = (0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * worldW
            let viewMid = originX + (w / 2) / sx
            if x - viewMid > worldW / 2 { x -= worldW } else if viewMid - x > worldW / 2 { x += worldW }
            return CGPoint(x: (x - originX) * sx, y: (y - originY) * sy)
        }
        func point(_ c: CLLocationCoordinate2D) -> CGPoint {
            let mp = MKMapPoint(c)
            var x = mp.x
            // Wrap so planes across the antimeridian land on the copy of the world we're looking at.
            let viewMid = originX + (w / 2) / sx
            if x - viewMid > worldW / 2 { x -= worldW } else if viewMid - x > worldW / 2 { x += worldW }
            return CGPoint(x: (x - originX) * sx, y: (mp.y - originY) * sy)
        }
    }

    /// Map-point space -> this view, from the map's visible rect (identical on iOS and macOS, no corner
    /// conversions, so it is immune to AppKit's bottom-left origin).
    private func projection() -> Projection? {
        guard let map, bounds.width > 10, map.bounds.width > 10 else { return nil }
        let r = map.visibleMapRect
        guard r.size.width > 0, r.size.height > 0 else { return nil }
        return Projection(originX: r.origin.x, originY: r.origin.y,
                          sx: Double(map.bounds.width) / r.size.width, sy: Double(map.bounds.height) / r.size.height,
                          worldW: MKMapSize.world.width, w: Double(map.bounds.width))
    }

    // MARK: drawing

    func render(mapMoving: Bool = false) {
        let t0 = CACurrentMediaTime()
        renderBody(mapMoving: mapMoving, now: t0)
        lastRenderAt = t0
        Perf.shared.frame(costMs: (CACurrentMediaTime() - t0) * 1000, mapMoving: mapMoving)
    }

    private func renderBody(mapMoving: Bool, now t0: CFTimeInterval) {
        guard let model, let map, let proj = projection() else { return }
        let rect = map.visibleMapRect
        let zoomChanged = abs(proj.sx - layoutOrigin.sx) > layoutOrigin.sx * 0.0005
        let dataChanged = model.storeVersion != lastStoreVersion || model.selectedHex != lastSelected
            || model.filterVersion != lastFilterVersion
        lastRect = rect
        // Pure pan between full layouts: shift every plane at once with one transform (exact, and 1 layer change
        // instead of thousands). A full layout still runs 15 times a second so planes keep flying while you pan.
        if mapMoving, !zoomChanged, !dataChanged, layoutOrigin.sx > 0, t0 - lastFullAt < 1.0 / 15 {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            planesRoot.setAffineTransform(CGAffineTransform(translationX: (layoutOrigin.x - proj.originX) * proj.sx,
                                                            y: (layoutOrigin.y - proj.originY) * proj.sy))
            CATransaction.commit()
            setLinkRate(fast: true)
            Perf.shared.panShifts += 1
            nextDue = t0 + 0.07          // a full layout right after the pan stops (fresh tap targets)
            return
        }
        lastFullAt = t0
        lastStoreVersion = model.storeVersion
        lastSelected = model.selectedHex
        lastFilterVersion = model.filterVersion
        layoutOrigin = (proj.originX, proj.originY, proj.sx)
        let all = model.store.aircraft
        let now = Date()
        let filter = model.settings.filter
        let selected = model.selectedHex
        let w = bounds.width, h = bounds.height
        let margin: CGFloat = 40
        var seen = Set<String>()
        var onScreen: [(String, Aircraft, CGPoint)] = []
        onScreen.reserveCapacity(all.count)
        // Rough box check first (cheap), then filter + exact position only for planes that can be on screen.
        let roughBox = Self.box(of: rect).padded(0.25)
        let checkFilter = filter.isActive
        for (hex, a) in all {
            if hex != selected {
                if !roughBox.contains(Geo.Point(lat: a.lat, lon: a.lon)) { continue }
                if checkFilter && !filter.allows(a) { continue }
            }
            let p = model.displayPosition(a, at: now)
            let pt = proj.point(lat: p.lat, lon: p.lon)
            guard pt.x > -margin, pt.y > -margin, pt.x < w + margin, pt.y < h + margin else { continue }
            onScreen.append((hex, a, pt))
        }
        // Zoom level from the projection (world = 256 pt at zoom 0): small icons when zoomed out, full size close in.
        let zoom = 20 + log2(max(proj.sx, 1e-9))
        let iconScale = CGFloat(min(1, max(0.4, 0.4 + (zoom - 3) * 0.1)))
        let wantLabels = model.settings.showLabels && zoom >= 6.3
        let maxLabels = zoom >= 9 ? 60 : (zoom >= 7.5 ? 30 : 16)
        // Parked planes shrink until you zoom into the airport, so busy airports don't turn into a pile of icons.
        let groundScale = CGFloat(min(1, max(0.35, (zoom - 7) * 0.16)))
        // Label priority: selected, emergencies, then the planes nearest the middle of the screen.
        let mid = CGPoint(x: w / 2, y: h / 2)
        var labelOrder = onScreen.map { ($0.0, $0.1, $0.2) }
        if wantLabels {
            labelOrder.sort { a, b in
                let pa = a.0 == selected ? 0 : (a.1.emergencyKind != nil ? 1 : 2)
                let pb = b.0 == selected ? 0 : (b.1.emergencyKind != nil ? 1 : 2)
                if pa != pb { return pa < pb }
                return hypot(a.2.x - mid.x, a.2.y - mid.y) < hypot(b.2.x - mid.x, b.2.y - mid.y)
            }
        }
        // Labels avoid each other AND other planes' icons.
        var placed: [CGRect] = []
        var labelled = Set<String>()
        let relayoutLabels = zoomChanged || model.selectedHex != labelSelected || t0 - lastLabelLayout > 0.5
        var icons: [(String, CGRect)] = []
        if wantLabels && relayoutLabels {
            icons = onScreen.map { hex, a, pt in
                let half = PlaneShapes.size(for: a.kind) * iconScale * 0.42
                return (hex, CGRect(x: pt.x - half, y: pt.y - half, width: half * 2, height: half * 2))
            }
        }
        if !relayoutLabels {
            labelled = lastLabelled.filter { all[$0] != nil && (wantLabels || $0 == selected) }
            if let s = selected, all[s] != nil { labelled.insert(s) }
        } else if wantLabels || selected != nil {
            for (hex, a, pt) in labelOrder where (wantLabels || hex == selected) && placed.count < maxLabels {
                if a.onGround && zoom < 10 && hex != selected { continue }
                let text = labelString(a, alt: Motion.predictedAltitude(a, at: now), units: model.settings.units)
                let width = labelWidth(text)
                let half = PlaneShapes.size(for: a.kind) * iconScale / 2
                let r = CGRect(x: pt.x - width / 2, y: pt.y + half + 2, width: width, height: 16).insetBy(dx: -3, dy: -2)
                if hex != selected, placed.contains(where: { $0.intersects(r) }) || icons.contains(where: { $0.0 != hex && $0.1.intersects(r) }) { continue }
                placed.append(r)
                labelled.insert(hex)
            }
        }
        if relayoutLabels { lastLabelled = labelled; lastLabelLayout = t0; labelSelected = model.selectedHex }
        let sc = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        planesRoot.setAffineTransform(.identity)
        var drawn: [String: CGPoint] = [:]
        drawn.reserveCapacity(onScreen.count)
        for (hex, a, pt) in onScreen {
            seen.insert(hex)
            let kind = a.kind
            let alt = Motion.predictedAltitude(a, at: now)
            let band = AltitudePalette.band(altitudeFt: alt, onGround: a.onGround)
            let state: PlaneImageCache.State = hex == selected ? .selected
                : (a.emergencyKind != nil ? .emergency : (selected != nil ? .dimmed : .normal))
            let key = "\(kind.rawValue)-\(band)-\(state.rawValue)"
            let l: CALayer
            if let existing = layersByHex[hex] { l = existing } else if let reused = layerPool.popLast() {
                l = reused; l.isHidden = false; layersByHex[hex] = l
            } else {
                l = CALayer(); l.contentsGravity = .resizeAspect
                planesRoot.addSublayer(l); layersByHex[hex] = l
            }
            if iconKey[hex] != key, let img = PlaneImageCache.shared.image(kind: kind, band: band, state: state, scale: sc) {
                l.contents = img
                l.bounds = CGRect(x: 0, y: 0, width: CGFloat(img.width) / sc, height: CGFloat(img.height) / sc)
                l.zPosition = state == .selected ? 1000 : (state == .emergency ? 900 : CGFloat(band))
                iconKey[hex] = key
            }
            l.position = pt
            let trk = a.trackDeg ?? 0
            let s = hex == selected ? max(iconScale, 0.85) : iconScale * (a.onGround ? groundScale : 1)
            if a.onGround && hex != selected && state != .emergency { l.zPosition = -1 }
            l.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(trk * .pi / 180)).scaledBy(x: s, y: s))
            drawn[hex] = pt
            if labelled.contains(hex) {
                let text = labelString(a, alt: alt, units: model.settings.units)
                let t: CATextLayer
                if let existing = labelsByHex[hex] { t = existing } else {
                    t = makeLabel(); planesRoot.addSublayer(t); labelsByHex[hex] = t
                }
                if labelText[hex] != text {
                    t.string = text
                    t.bounds = CGRect(x: 0, y: 0, width: ceil(labelWidth(text)), height: 16)
                    labelText[hex] = text
                }
                t.isHidden = false
                t.zPosition = l.zPosition + 0.5
                t.position = CGPoint(x: pt.x, y: pt.y + PlaneShapes.size(for: kind) * iconScale / 2 + 10)
            } else if let t = labelsByHex[hex] {
                t.isHidden = true
            }
        }
        if let sel = selected, let pt = drawn[sel] {
            selectionRing.isHidden = false
            selectionRing.position = pt
        } else {
            selectionRing.isHidden = true
        }
        for (hex, l) in layersByHex where !seen.contains(hex) {
            l.isHidden = true; layerPool.append(l); layersByHex[hex] = nil; iconKey[hex] = nil
            labelsByHex[hex]?.removeFromSuperlayer(); labelsByHex[hex] = nil; labelText[hex] = nil
        }
        if layerPool.count > 400 { layerPool.suffix(layerPool.count - 400).forEach { $0.removeFromSuperlayer() }; layerPool.removeLast(layerPool.count - 400) }
        CATransaction.commit()
        drawnAt = drawn
        Perf.shared.onScreen = onScreen.count
        // Next redraw when the fastest plane on screen has moved half a point (at least 1/60 s, at most 1 s).
        let midLat = Self.box(of: rect).center.lat
        let ptPerNM = MKMapPointsPerMeterAtLatitude(midLat) * 1852 * proj.sx
        let fastestKt = onScreen.reduce(0.0) { m, x in x.1.onGround ? m : max(m, x.1.groundSpeedKt ?? 0) }
        let ptPerSec = fastestKt / 3600 * ptPerNM
        var interval = ptPerSec > 0 ? min(1.0, max(1.0 / 60, 0.5 / ptPerSec)) : 1.0
        // A fresh fix glides in over 1.6 s; keep frames coming only while some glide is still visibly moving.
        let nowDate = Date()
        let ptPerDeg = ptPerNM * 60
        var gliding = false
        for (hex, _, _) in onScreen {
            guard let c = model.corrections[hex] else { continue }
            let e = nowDate.timeIntervalSince(c.start)
            guard e >= 0, e < Motion.Correction.blend else { continue }
            if hypot(c.dLat, c.dLon * cos(midLat * .pi / 180)) * ptPerDeg > 0.75 { gliding = true; break }
        }
        if gliding { interval = min(interval, 1.0 / 30) }
        settleUntil = 0
        nextDue = t0 + interval
        Perf.shared.interval = interval
        setLinkRate(fast: mapMoving || interval < 1.0 / 45)
    }

    #if os(iOS)
    static let labelFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    #else
    static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    #endif

    private func makeLabel() -> CATextLayer {
        let t = CATextLayer()
        t.font = Self.labelFont
        t.fontSize = 10
        t.alignmentMode = .center
        t.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        t.backgroundColor = CGColor(srgbRed: 0.06, green: 0.08, blue: 0.12, alpha: 0.62)
        t.cornerRadius = 8
        t.contentsScale = scale
        t.borderColor = CGColor(gray: 1, alpha: 0.16)
        t.borderWidth = 0.5
        return t
    }

    private func labelString(_ a: Aircraft, alt: Int?, units: Units) -> String {
        let alt = units.altitudeShort(alt, onGround: a.onGround)
        return alt.isEmpty ? a.title : "\(a.title)  \(alt)"
    }

    static func box(of r: MKMapRect) -> GeoBox {
        let nw = MKMapPoint(x: r.minX, y: r.minY).coordinate, se = MKMapPoint(x: r.maxX, y: r.maxY).coordinate
        if r.size.width >= MKMapSize.world.width * 0.98 { return GeoBox(south: se.latitude, west: -180, north: nw.latitude, east: 180) }
        return GeoBox(south: se.latitude, west: nw.longitude, north: nw.latitude, east: se.longitude)
    }

    /// How far the plane layer is shifted right now (pans move it as one piece between full layouts).
    var rootOffset: CGPoint { let t = planesRoot.affineTransform(); return CGPoint(x: t.tx, y: t.ty) }

    /// Nearest plane to a tap, within 24 pt.
    func plane(near tap: CGPoint) -> String? {
        let t = planesRoot.affineTransform()
        let p = CGPoint(x: tap.x - t.tx, y: tap.y - t.ty)
        var best: (String, CGFloat)?
        for (hex, q) in drawnAt {
            let d = hypot(q.x - p.x, q.y - p.y)
            if d < 24, best == nil || d < best!.1 { best = (hex, d) }
        }
        return best?.0
    }
}
