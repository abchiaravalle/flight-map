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
    private var link: CADisplayLink?
    private var frame_ = 0
    private let planesRoot = CALayer()

    #if os(iOS)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(planesRoot)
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
    #endif
    required init?(coder: NSCoder) { fatalError() }

    private var scale: CGFloat {
        #if os(iOS)
        return window?.screen.scale ?? 3
        #else
        return window?.backingScaleFactor ?? 2
        #endif
    }

    func startLink() {
        guard link == nil else { return }
        let proxy = LinkProxy(self)
        #if os(iOS)
        let l = CADisplayLink(target: proxy, selector: #selector(LinkProxy.tick))
        #else
        let l = self.displayLink(target: proxy, selector: #selector(LinkProxy.tick))
        #endif
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stopLink() { link?.invalidate(); link = nil }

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

    private func projection() -> Projection? {
        guard let map, bounds.width > 10 else { return nil }
        #if os(iOS)
        let tl = CGPoint(x: 0, y: 0), br = CGPoint(x: map.bounds.width, y: map.bounds.height)
        #else
        let tl = CGPoint(x: 0, y: map.bounds.height), br = CGPoint(x: map.bounds.width, y: 0)
        #endif
        let a = MKMapPoint(map.convert(tl, toCoordinateFrom: map)), b = MKMapPoint(map.convert(br, toCoordinateFrom: map))
        var bx = b.x
        let worldW = MKMapSize.world.width
        if bx <= a.x { bx += worldW }
        guard bx - a.x > 0, b.y - a.y > 0 else { return nil }
        return Projection(originX: a.x, originY: a.y, sx: Double(map.bounds.width) / (bx - a.x),
                          sy: Double(map.bounds.height) / (b.y - a.y), worldW: worldW, w: Double(map.bounds.width))
    }

    // MARK: drawing

    func render() {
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
        let showLabels = model.settings.showLabels && onScreen.count <= 140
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
            l.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(trk * .pi / 180)))
            drawn[hex] = pt
            if showLabels || hex == selected {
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
                t.position = CGPoint(x: pt.x, y: pt.y + l.bounds.height / 2 + 6)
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
