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
    private var frame_ = 0
    private let planesRoot = CALayer()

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
        if model?.debugLog == true { print("FMLOG \(Date().timeIntervalSince1970) OVERLAY window=\(window != nil) id=\(ObjectIdentifier(self).hashValue)") }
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
        var fired = 0
        let dbg = model?.debugLog == true
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            fired += 1
            if dbg, fired % 1200 == 1 { print("FMLOG \(Date().timeIntervalSince1970) TICK \(fired) owner=\(proxy.owner != nil)") }
            proxy.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if model?.debugLog == true { print("FMLOG \(Date().timeIntervalSince1970) TIMER start id=\(ObjectIdentifier(self).hashValue)") }
    }
    func stopLink() { timer?.invalidate(); timer = nil }
    #endif

    private final class LinkProxy: NSObject {
        weak var owner: PlaneOverlayView?
        init(_ o: PlaneOverlayView) { owner = o }
        @objc func tick() { MainActor.assumeIsolated { owner?.render() } }
    }

    // MARK: projection

    /// Linear map from MKMapPoint space to this view, rebuilt each frame from two corner conversions
    /// (exact for a north-up, flat map, which is how this app shows it).
    private struct Projection {
        var originX: Double, originY: Double, sx: Double, sy: Double, worldW: Double, w: Double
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

    private var renderCalls = 0
    func render() {
        renderCalls += 1
        if model?.debugLog == true, renderCalls % 600 == 1 {
            print("FMLOG \(Date().timeIntervalSince1970) RENDER id=\(ObjectIdentifier(self).hashValue) calls=\(renderCalls) model=\(model != nil) map=\(map != nil) bounds=\(bounds.size) mapBounds=\(map?.bounds.size ?? .zero) proj=\(projection() != nil) window=\(window != nil)")
        }
        guard let model, let proj = projection() else { return }
        let all = model.store.aircraft
        // Thin out frames when the screen is crowded (positions barely move between frames anyway).
        frame_ += 1
        let skip = all.count > 2500 ? 3 : all.count > 900 ? 2 : 1
        if frame_ % skip != 0 { return }

        let now = Date()
        let filter = model.settings.filter
        let selected = model.selectedHex
        let w = bounds.width, h = bounds.height
        let margin: CGFloat = 40
        var seen = Set<String>()
        var onScreen: [(String, Aircraft, CGPoint)] = []
        onScreen.reserveCapacity(all.count)
        for (hex, a) in all where filter.allows(a) || hex == selected {
            let p = model.displayPosition(a, at: now)
            let pt = proj.point(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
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
        var icons: [(String, CGRect)] = []
        if wantLabels {
            icons = onScreen.map { hex, a, pt in
                let half = PlaneShapes.size(for: a.kind) * iconScale * 0.42
                return (hex, CGRect(x: pt.x - half, y: pt.y - half, width: half * 2, height: half * 2))
            }
        }
        if wantLabels || selected != nil {
            for (hex, a, pt) in labelOrder where (wantLabels || hex == selected) && placed.count < maxLabels {
                if a.onGround && zoom < 10 && hex != selected { continue }
                let text = labelString(a, alt: Motion.predictedAltitude(a, at: now), units: model.settings.units)
                let width = (text as NSString).size(withAttributes: [.font: Self.labelFont]).width + 10
                let half = PlaneShapes.size(for: a.kind) * iconScale / 2
                let r = CGRect(x: pt.x - width / 2, y: pt.y + half + 2, width: width, height: 16).insetBy(dx: -3, dy: -2)
                if hex != selected, placed.contains(where: { $0.intersects(r) }) || icons.contains(where: { $0.0 != hex && $0.1.intersects(r) }) { continue }
                placed.append(r)
                labelled.insert(hex)
            }
        }
        let sc = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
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
            if let existing = layersByHex[hex] { l = existing } else {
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
                    let size = (text as NSString).size(withAttributes: [.font: Self.labelFont])
                    t.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 10, height: 16)
                    labelText[hex] = text
                }
                t.isHidden = false
                t.zPosition = l.zPosition + 0.5
                t.position = CGPoint(x: pt.x, y: pt.y + PlaneShapes.size(for: kind) * iconScale / 2 + 10)
            } else if let t = labelsByHex[hex] {
                t.isHidden = true
            }
        }
        for (hex, l) in layersByHex where !seen.contains(hex) {
            l.removeFromSuperlayer(); layersByHex[hex] = nil; iconKey[hex] = nil
            labelsByHex[hex]?.removeFromSuperlayer(); labelsByHex[hex] = nil; labelText[hex] = nil
        }
        CATransaction.commit()
        drawnAt = drawn
        if model.debugLog, frame_ % 120 == 0 {
            let first = drawn.first.map { "\($0.value)" } ?? "-"
            print("FMLOG \(Date().timeIntervalSince1970) DRAW all=\(all.count) onscreen=\(onScreen.count) bounds=\(bounds.size) layerBounds=\(String(describing: (layer as CALayer?)?.bounds.size)) sub=\(planesRoot.sublayers?.count ?? 0) first=\(first) sx=\(proj.sx)")
        }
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

    /// Nearest plane to a tap, within 24 pt.
    func plane(near p: CGPoint) -> String? {
        var best: (String, CGFloat)?
        for (hex, q) in drawnAt {
            let d = hypot(q.x - p.x, q.y - p.y)
            if d < 24, best == nil || d < best!.1 { best = (hex, d) }
        }
        return best?.0
    }
}
