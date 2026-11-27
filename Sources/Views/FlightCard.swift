import SwiftUI

/// The selected flight. Compact on iPhone (a bottom glass card that expands), full in the iPad/Mac side panel.
struct FlightCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let compact: Bool
    @State private var expanded = false

    var body: some View {
        if let a = model.selected {
            let d = model.selectedDetails
            let airline = model.catalog.airline(forCallsign: a.callsign)
            VStack(alignment: .leading, spacing: 12) {
                if compact {
                    Capsule().fill(.secondary.opacity(0.5)).frame(width: 36, height: 5).frame(maxWidth: .infinity)
                        .padding(.top, -6).accessibilityHidden(true)
                }
                header(a, airline: airline, route: d?.resolved?.destination != nil ? d?.route : nil)
                if let saved = model.savedEntry(for: a), saved.kind == .flownOn { flownBadge(saved) }
                switch d?.resolved {
                case .confirmed(let o, let dest, let src)?, .plausible(let o, let dest, let src)?:
                    RouteStrip(origin: o, destination: dest, aircraft: a, source: src).transition(.opacity)
                case .originOnly(let o, let since)?:
                    OriginOnlyStrip(origin: o, since: since, aircraft: a).transition(.opacity)
                case .unknown?:
                    EmptyView()
                case nil:
                    if a.callsign != nil { RouteStrip.placeholder }
                }
                TimelineView(.periodic(from: .now, by: 1)) { ctx in stats(a, at: ctx.date) }
                actions(a)
                if !compact || expanded {
                    PhotoView(photo: d?.photo, checked: d?.photoChecked ?? false)
                    details(a, airline: airline)
                } else {
                    Button { withAnimation(.spring(duration: 0.35)) { expanded = true } } label: {
                        Label("Photo and details", systemImage: "chevron.up").font(.footnote.weight(.semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityIdentifier("moreDetails")
                }
            }
            .padding(16)
            .frame(maxWidth: compact ? 640 : .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
            .contentShape(.rect(cornerRadius: Theme.corner))
            .onChange(of: model.selectedHex) { _, _ in expanded = false }
            .gesture(DragGesture(minimumDistance: 20).onEnded { g in
                guard compact else { return }
                withAnimation(.spring(duration: 0.35)) {
                    if g.translation.height < -30 { expanded = true }
                    else if g.translation.height > 30 { if expanded { expanded = false } else { model.select(nil) } }
                }
            })
            .animation(.easeOut(duration: 0.2), value: model.selectedDetails?.resolved)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("flightCard")
        }
    }

    // MARK: pieces

    private func header(_ a: Aircraft, airline: Catalog.Airline?, route: FlightRoute?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(route?.iataFlight.flatMap { $0.isEmpty ? nil : $0 } ?? a.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                    if let e = a.emergencyKind {
                        Label(e.label, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.red)
                            .accessibilityLabel(e.label)
                    }
                    if a.military { Tag("Military") }
                }
                let (who, what) = subtitle(a, airline: airline, route: route)
                if let who { Text(who).font(.subheadline.weight(.medium)).lineLimit(1) }
                Text(what)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            Button { model.select(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")
        }
    }

    /// Line 1: who flies it. Line 2: the codes (callsign when the title is the flight number, type, registration).
    private func subtitle(_ a: Aircraft, airline: Catalog.Airline?, route: FlightRoute?) -> (String?, String) {
        let who = route?.airlineName ?? airline?.name ?? a.owner?.capitalized
        var codes: [String] = []
        if route?.iataFlight != nil, let cs = a.callsign { codes.append(cs) }
        if let t = a.typeCode { codes.append(t) }
        if let r = a.registration { codes.append(r) }
        if codes.isEmpty { codes.append(a.hex.uppercased()) }
        return (who, codes.joined(separator: " · "))
    }

    private func stats(_ a: Aircraft, at t: Date) -> some View {
        let u = model.settings.units
        let alt = Motion.predictedAltitude(a, at: t)
        let age = max(0, t.timeIntervalSince(a.positionTime))
        return VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Stat(title: "Altitude", value: u.altitude(alt, onGround: a.onGround), tint: Theme.altitudeColor(alt, onGround: a.onGround))
                    Stat(title: "Speed", value: u.speed(a.groundSpeedKt))
                    Stat(title: "Heading", value: a.trackDeg.map { "\(Int($0.rounded()))°" } ?? "—")
                    Stat(title: "Climb", value: a.onGround ? "—" : u.verticalRate(a.verticalRateFpm))
                }
            }
            if age > 30 {
                Label("Last heard \(Int(age)) seconds ago", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func details(_ a: Aircraft, airline: Catalog.Airline?) -> some View {
        let u = model.settings.units
        return VStack(alignment: .leading, spacing: 0) {
            DetailRow("Aircraft", a.typeName?.capitalized ?? a.typeCode ?? "Unknown")
            if let o = a.owner { DetailRow("Operator", o.capitalized) }
            if let y = a.year { DetailRow("Built", y) }
            if let r = a.registration { DetailRow("Registration", r) }
            DetailRow("Transponder", a.hex.uppercased())
            if let s = a.squawk { DetailRow("Squawk", s, highlight: a.emergencyKind != nil) }
            if let g = a.geoAltitudeFt, !a.onGround { DetailRow("GPS altitude", u.altitude(g)) }
            if let r = airline?.radio, !r.isEmpty { DetailRow("Radio callsign", r.capitalized) }
            DetailRow("Position from", "\(a.positionSource.label) via \(a.feed.name)")
            if let src = model.selectedDetails?.resolved?.source {
                DetailRow("Route from", src == .aircraftMessages ? "The plane's own messages (Airframes)"
                          : src == .approach ? "Its approach right now" : "Airline schedule (adsbdb), matched to its take-off")
            }
        }
        .font(.subheadline)
    }

    private func flownBadge(_ p: SavedPlane) -> some View {
        Label {
            Text(["You flew on this plane", p.flownOn.map { $0.formatted(date: .abbreviated, time: .omitted) }, p.note.isEmpty ? nil : p.note]
                .compactMap { $0 }.joined(separator: " · "))
        } icon: { Image(systemName: "star.fill") }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.accent.opacity(0.14), in: .rect(cornerRadius: 10))
    }

    private func actions(_ a: Aircraft) -> some View {
        @Bindable var model = model
        let saved = model.savedEntry(for: a)
        return HStack(spacing: 8) {
            Button {
                if saved != nil { model.editingSaved = saved } else { model.save(a) }
            } label: {
                Label(saved == nil ? "Save" : "Saved", systemImage: saved == nil ? "star" : "star.fill")
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(saved == nil ? Color.primary : Theme.accent)
            }
            .buttonStyle(.glass)
            .disabled(a.registration == nil)
            .accessibilityIdentifier("saveButton")
            Button {
                model.following.toggle()
                if model.following { model.centerRequest = .init(center: a.coordinate, spanDeg: nil) }
            } label: {
                Label(model.following ? "Following" : "Follow", systemImage: model.following ? "location.fill" : "location")
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(model.following ? Theme.accent : .primary)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("follow")
            ShareLink(item: shareText(a)) {
                Image(systemName: "square.and.arrow.up").frame(width: 30)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Share")
        }
        .controlSize(.large)
        .labelStyle(.titleAndIcon)
    }

    private func shareText(_ a: Aircraft) -> String {
        let r = model.selectedDetails?.resolved
        var s = a.title
        if let o = r?.origin?.code, let d = r?.destination?.code { s += " \(o) to \(d)" }
        else if let o = r?.origin?.code { s += " from \(o)" }
        s += ", \(model.settings.units.altitude(a.altitudeFt, onGround: a.onGround))"
        return s
    }
}

struct Tag: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.caption2.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 3)
            .background(.white.opacity(0.14), in: Capsule())
    }
}

struct Stat: View {
    let title: String, value: String
    var tint: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 5) {
                if let tint { Circle().fill(tint).frame(width: 7, height: 7) }
                Text(value).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct DetailRow: View {
    let label: String, value: String
    var highlight = false
    init(_ l: String, _ v: String, highlight: Bool = false) { label = l; value = v; self.highlight = highlight }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).foregroundStyle(highlight ? .red : .primary).textSelection(.enabled)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(.primary.opacity(0.07)).frame(height: 0.5) }
    }
}

/// Origin -> destination with a progress line and the plane on it.
struct RouteStrip: View {
    @Environment(AppModel.self) private var model
    let origin: Airport
    let destination: Airport
    let aircraft: Aircraft
    var source: RouteResolver.Source = .schedule

    /// Same size as the real strip, shown while the route is being looked up (no jump when it arrives).
    static var placeholder: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 4) { bar(44, 18); bar(70, 10) }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) { bar(44, 18); bar(70, 10) }
            }
            Capsule().fill(.white.opacity(0.10)).frame(height: 4).padding(.vertical, 6)
        }
        .padding(12)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 18))
        .accessibilityLabel("Looking up the route")
        .accessibilityIdentifier("routeLoading")
    }
    private static func bar(_ w: CGFloat, _ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.12)).frame(width: w, height: h)
    }
    var body: some View {
        let o: Airport? = origin, d: Airport? = destination
        let progress: Double? = {
            guard let o, let d else { return nil }
            let op = Geo.Point(lat: o.lat, lon: o.lon), dp = Geo.Point(lat: d.lat, lon: d.lon)
            let total = Geo.distanceNM(op, dp)
            guard total > 1 else { return nil }
            let off = Geo.trackOffsets(of: Geo.Point(lat: aircraft.lat, lon: aircraft.lon), from: op, to: dp)
            return min(1, max(0, off.along / total))
        }()
        let remaining: Double? = d.map { Geo.distanceNM(Geo.Point(lat: aircraft.lat, lon: aircraft.lon), Geo.Point(lat: $0.lat, lon: $0.lon)) }
        VStack(spacing: 8) {
            HStack(alignment: .top) {
                end(o, alignment: .leading)
                Spacer()
                end(d, alignment: .trailing)
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14)).frame(height: 4)
                    Capsule().fill(Theme.accent).frame(width: max(4, w * (progress ?? 0)), height: 4)
                    Image(systemName: "airplane")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .offset(x: min(w - 16, max(0, w * (progress ?? 0) - 8)))
                }
                .frame(height: 16)
            }
            .frame(height: 16)
            if let remaining, !aircraft.onGround {
                HStack {
                    Text(source == .approach ? "Landing now · \(model.settings.units.distance(remaining)) out" : "\(model.settings.units.distance(remaining)) to go")
                    if let gs = aircraft.groundSpeedKt, gs > 60 {
                        Spacer()
                        Text("about \(eta(remaining / gs)) at this speed")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private func eta(_ hours: Double) -> String {
        let m = Int((hours * 60).rounded())
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    @ViewBuilder private func end(_ a: Airport?, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(a?.code ?? "—").font(.title3.weight(.bold).monospaced())
            Text(a?.city.isEmpty == false ? a!.city : (a?.name ?? "Unknown")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: 150, alignment: alignment == .leading ? .leading : .trailing)
    }
}

/// Planespotters photo. Their terms: credit the photographer next to the image, and the photo must link to its
/// page on planespotters.net; images are shown straight from their URLs and never saved.
struct PhotoView: View {
    let photo: AircraftPhoto?
    let checked: Bool
    @Environment(\.openURL) private var openURL
    var body: some View {
        if let p = photo {
            VStack(alignment: .leading, spacing: 6) {
                Button { if let l = p.link { openURL(l) } } label: {
                    AsyncImage(url: p.large ?? p.thumbnail, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                        switch phase {
                        case .success(let img): img.resizable().aspectRatio(contentMode: .fill)
                        case .failure: Color.white.opacity(0.06).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                        default: Color.white.opacity(0.06).overlay(ProgressView())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 170)
                    .clipShape(.rect(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Aircraft photo. Opens on Planespotters.net")
                Link(destination: p.link ?? URL(string: "https://www.planespotters.net")!) {
                    Text("Photo © \(p.photographer ?? "Unknown") · Planespotters.net")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .underline()
                }
            }
        } else if !checked {
            RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.06)).frame(height: 170).overlay(ProgressView())
        }
    }
}


/// The flight's take-off airport is known from its own path, but its destination isn't (no matching published route).
struct OriginOnlyStrip: View {
    @Environment(AppModel.self) private var model
    let origin: Airport
    let since: Date
    let aircraft: Aircraft
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let mins = max(0, Int(ctx.date.timeIntervalSince(since) / 60))
            let flown = Geo.distanceNM(Geo.Point(lat: origin.lat, lon: origin.lon), Geo.Point(lat: aircraft.lat, lon: aircraft.lon))
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(origin.code).font(.title3.weight(.bold).monospaced())
                    Text(origin.city.isEmpty ? origin.name : origin.city).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "airplane").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(aircraft.onGround ? "On the ground" : "Took off \(mins < 60 ? "\(mins) min" : "\(mins / 60) h \(mins % 60) min") ago")
                        .font(.subheadline.weight(.semibold))
                    Text(aircraft.onGround ? " " : "\(model.settings.units.distance(flown)) from \(origin.code) · destination unknown")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("originOnly")
    }
}
