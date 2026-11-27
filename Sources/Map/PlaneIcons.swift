import CoreGraphics
import Foundation

/// Top-down plane silhouettes, drawn in code (no image assets, so they stay sharp at any size).
/// Coordinates are a -1...1 box with the nose pointing UP (negative y), y growing downward.
enum PlaneShapes {
    static func path(for kind: PlaneKind) -> CGPath {
        let p = CGMutablePath()
        func mirrored(_ pts: [CGPoint]) {
            p.addLines(between: pts); p.closeSubpath()
            p.addLines(between: pts.map { CGPoint(x: -$0.x, y: $0.y) }); p.closeSubpath()
        }
        func fuselage(width w: CGFloat, top: CGFloat, bottom: CGFloat) {
            p.addRoundedRect(in: CGRect(x: -w, y: top, width: 2 * w, height: bottom - top), cornerWidth: w, cornerHeight: w * 2.2)
        }
        switch kind {
        case .jet, .unknown:
            fuselage(width: 0.1, top: -0.96, bottom: 0.9)
            mirrored([CGPoint(x: 0.08, y: -0.2), CGPoint(x: 0.96, y: 0.26), CGPoint(x: 0.96, y: 0.38), CGPoint(x: 0.08, y: 0.14)])
            mirrored([CGPoint(x: 0.07, y: 0.6), CGPoint(x: 0.42, y: 0.84), CGPoint(x: 0.42, y: 0.93), CGPoint(x: 0.07, y: 0.82)])
            p.addEllipse(in: CGRect(x: 0.3, y: -0.08, width: 0.12, height: 0.26))
            p.addEllipse(in: CGRect(x: -0.42, y: -0.08, width: 0.12, height: 0.26))
        case .heavy:
            fuselage(width: 0.12, top: -0.98, bottom: 0.92)
            mirrored([CGPoint(x: 0.1, y: -0.24), CGPoint(x: 0.98, y: 0.24), CGPoint(x: 0.98, y: 0.36), CGPoint(x: 0.1, y: 0.16)])
            mirrored([CGPoint(x: 0.09, y: 0.6), CGPoint(x: 0.46, y: 0.84), CGPoint(x: 0.46, y: 0.94), CGPoint(x: 0.09, y: 0.82)])
            for x in [0.28, 0.58] as [CGFloat] {
                p.addEllipse(in: CGRect(x: x, y: -0.14 + (x - 0.28) * 0.5, width: 0.13, height: 0.28))
                p.addEllipse(in: CGRect(x: -x - 0.13, y: -0.14 + (x - 0.28) * 0.5, width: 0.13, height: 0.28))
            }
        case .turboprop:
            fuselage(width: 0.1, top: -0.9, bottom: 0.9)
            mirrored([CGPoint(x: 0.08, y: -0.16), CGPoint(x: 0.98, y: -0.1), CGPoint(x: 0.98, y: 0.04), CGPoint(x: 0.08, y: 0.08)])
            mirrored([CGPoint(x: 0.07, y: 0.62), CGPoint(x: 0.4, y: 0.7), CGPoint(x: 0.4, y: 0.82), CGPoint(x: 0.07, y: 0.84)])
            for x in [0.4, -0.4] as [CGFloat] {
                p.addRoundedRect(in: CGRect(x: x - 0.06, y: -0.36, width: 0.12, height: 0.42), cornerWidth: 0.05, cornerHeight: 0.05)
                p.addRect(CGRect(x: x - 0.2, y: -0.4, width: 0.4, height: 0.04))
            }
        case .light:
            fuselage(width: 0.11, top: -0.72, bottom: 0.88)
            mirrored([CGPoint(x: 0.09, y: -0.36), CGPoint(x: 0.98, y: -0.34), CGPoint(x: 0.98, y: -0.14), CGPoint(x: 0.09, y: -0.12)])
            mirrored([CGPoint(x: 0.08, y: 0.66), CGPoint(x: 0.38, y: 0.68), CGPoint(x: 0.38, y: 0.84), CGPoint(x: 0.08, y: 0.86)])
            p.addRect(CGRect(x: -0.26, y: -0.8, width: 0.52, height: 0.05))
        case .helicopter:
            // Cabin, tail boom with a small tail rotor, and two crossed main-rotor blades.
            p.addEllipse(in: CGRect(x: -0.24, y: -0.58, width: 0.48, height: 0.74))
            p.addRect(CGRect(x: -0.05, y: 0.1, width: 0.1, height: 0.74))
            p.addRect(CGRect(x: -0.2, y: 0.78, width: 0.4, height: 0.07))
            let blades = CGMutablePath()
            blades.move(to: CGPoint(x: -0.9, y: -0.9)); blades.addLine(to: CGPoint(x: 0.9, y: 0.6))
            blades.move(to: CGPoint(x: 0.9, y: -0.9)); blades.addLine(to: CGPoint(x: -0.9, y: 0.6))
            p.addPath(blades.copy(strokingWithWidth: 0.09, lineCap: .round, lineJoin: .round, miterLimit: 2))
        case .glider:
            fuselage(width: 0.07, top: -0.8, bottom: 0.9)
            mirrored([CGPoint(x: 0.06, y: -0.3), CGPoint(x: 1.0, y: -0.24), CGPoint(x: 1.0, y: -0.16), CGPoint(x: 0.06, y: -0.14)])
            mirrored([CGPoint(x: 0.05, y: 0.76), CGPoint(x: 0.3, y: 0.78), CGPoint(x: 0.3, y: 0.86), CGPoint(x: 0.05, y: 0.88)])
        case .balloon:
            p.addEllipse(in: CGRect(x: -0.62, y: -0.8, width: 1.24, height: 1.24))
            p.addRect(CGRect(x: -0.16, y: 0.5, width: 0.32, height: 0.26))
        case .drone:
            let arms = CGMutablePath()
            arms.move(to: CGPoint(x: -0.6, y: -0.6)); arms.addLine(to: CGPoint(x: 0.6, y: 0.6))
            arms.move(to: CGPoint(x: 0.6, y: -0.6)); arms.addLine(to: CGPoint(x: -0.6, y: 0.6))
            p.addPath(arms.copy(strokingWithWidth: 0.16, lineCap: .round, lineJoin: .round, miterLimit: 2))
            for (x, y) in [(-0.6, -0.6), (0.6, -0.6), (-0.6, 0.6), (0.6, 0.6)] as [(CGFloat, CGFloat)] {
                p.addEllipse(in: CGRect(x: x - 0.28, y: y - 0.28, width: 0.56, height: 0.56))
            }
        case .ground:
            p.addRoundedRect(in: CGRect(x: -0.42, y: -0.62, width: 0.84, height: 1.24), cornerWidth: 0.22, cornerHeight: 0.22)
        }
        return p
    }

    /// Icon edge length in points.
    static func size(for kind: PlaneKind) -> CGFloat {
        switch kind {
        case .heavy: return 34
        case .jet, .unknown: return 28
        case .turboprop: return 26
        case .light, .glider: return 22
        case .helicopter: return 24
        case .balloon, .drone: return 18
        case .ground: return 12
        }
    }
}

/// Renders and caches plane images per (kind, altitude band, state, scale).
final class PlaneImageCache {
    static let shared = PlaneImageCache()
    private var cache: [String: CGImage] = [:]

    enum State: Int { case normal, selected, emergency, dimmed, marker }

    func image(kind: PlaneKind, band: Int, state: State, scale: CGFloat) -> CGImage? {
        let key = "\(kind.rawValue)-\(band)-\(state.rawValue)-\(Int(scale * 10))"
        if let c = cache[key] { return c }
        let img = render(kind: kind, band: band, state: state, scale: scale)
        cache[key] = img
        return img
    }

    private func render(kind: PlaneKind, band: Int, state: State, scale: CGFloat) -> CGImage? {
        let pt = PlaneShapes.size(for: kind) * (state == .selected ? 1.25 : 1)
        let pad: CGFloat = 6
        let px = Int(((pt + pad * 2) * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // CG's origin is bottom-left: flip so the shape's -y (nose) ends up at the TOP of the image.
        ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: pad + pt / 2, y: pad + pt / 2)
        ctx.scaleBy(x: pt / 2, y: pt / 2)
        let path = PlaneShapes.path(for: kind)
        if state == .marker {      // lag test: flat pure cyan, nothing else, so it can be found in video frames
            ctx.addPath(path); ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)); ctx.fillPath()
            return ctx.makeImage()
        }
        let fill: CGColor
        switch state {
        case .emergency: fill = CGColor(srgbRed: 1, green: 0.23, blue: 0.27, alpha: 1)
        case .selected: fill = CGColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 1)
        case .marker: fill = CGColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)
        case .dimmed:
            let c = AltitudePalette.bandColor(band); fill = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.55)
        case .normal:
            let c = AltitudePalette.bandColor(band); fill = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        }
        // Soft shadow so planes lift off any map style, then a thin dark outline, then the fill.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3.5 / (pt / 2), color: CGColor(gray: 0, alpha: 0.55))
        ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0.05, alpha: state == .dimmed ? 0.35 : 0.7))
        ctx.setLineWidth(1.1 / (pt / 2)); ctx.setLineJoin(.round)
        ctx.strokePath()
        // Specular streak down the spine: reads as a lit, glassy body at large sizes.
        if state != .dimmed, kind != .ground {
            ctx.addPath(path); ctx.clip()
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                               colors: [CGColor(gray: 1, alpha: 0.42), CGColor(gray: 1, alpha: 0)] as CFArray,
                               locations: [0, 1])!
            ctx.drawLinearGradient(g, start: CGPoint(x: -0.6, y: -1), end: CGPoint(x: 0.4, y: 0.6), options: [])
        }
        return ctx.makeImage()
    }
}
