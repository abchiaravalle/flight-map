import SwiftUI

// MARK: - Search

struct SearchResultsView: View {
    @Environment(AppModel.self) private var model
    let onDone: () -> Void
    var maxHeight: CGFloat = 460
    @State private var contentHeight: CGFloat = 80

    var body: some View {
        let r = model.search
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if model.searchText.trimmingCharacters(in: .whitespaces).count < 2 {
                    hint
                } else {
                    // An airline name match ("delta") leads with the airline; codes and numbers lead with planes.
                    let airlineFirst = r.airlines.first.map { $0.name.lowercased().hasPrefix(model.searchText.lowercased().trimmingCharacters(in: .whitespaces)) } ?? false
                    if airlineFirst { section("Show only this airline"); ForEach(r.airlines.prefix(1), id: \.icao) { a in airlineRow(a) } }
                    if !r.live.isEmpty { section("On the map") ; ForEach(r.live) { a in planeRow(a, live: true) } }
                    if !r.worldwide.isEmpty { section("Elsewhere in the world"); ForEach(r.worldwide) { a in planeRow(a, live: false) } }
                    if r.lookingUp { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking worldwide…") }
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8) }
                    if !r.airports.isEmpty { section("Airports"); ForEach(r.airports) { a in airportRow(a) } }
                    if !airlineFirst, !r.airlines.isEmpty { section("Show only this airline"); ForEach(r.airlines, id: \.icao) { a in airlineRow(a) } }
                    if r.isEmpty && !r.lookingUp {
                        Text("Nothing flying matches “\(model.searchText)” right now.")
                            .font(.subheadline).foregroundStyle(.secondary).padding(12)
                    }
                }
            }
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, maxHeight))   // hug the results; scroll only past the cap
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchResults")
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Search anything that's flying").font(.subheadline.weight(.semibold))
            Text("Flight numbers like DL500, callsigns, tail numbers like N526DN, airports like ATL or Heathrow, airline names, or 7700 for emergencies.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func section(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private func planeRow(_ a: Aircraft, live: Bool) -> some View {
        Button {
            onDone()
            if live { model.select(a.hex, center: true); model.showingSearch = false; model.searchText = "" } else { model.open(a) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "airplane").rotationEffect(.degrees((a.trackDeg ?? 90) - 90))
                    .foregroundStyle(Theme.altitudeColor(a.altitudeFt, onGround: a.onGround)).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.title).font(.body.weight(.semibold))
                    Text([model.catalog.airline(forCallsign: a.callsign)?.name, a.typeCode, a.registration].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(model.settings.units.altitudeShort(a.altitudeFt, onGround: a.onGround)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func airportRow(_ a: Airport) -> some View {
        Button { onDone(); model.open(a) } label: {
            HStack(spacing: 12) {
                Text(a.code).font(.callout.weight(.bold).monospaced()).frame(width: 48, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).lineLimit(1)
                    Text([a.city, a.country].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func airlineRow(_ a: Catalog.Airline) -> some View {
        Button { onDone(); model.filterTo(a) } label: {
            HStack(spacing: 12) {
                Text(a.iata.isEmpty ? a.icao : a.iata).font(.callout.weight(.bold).monospaced()).frame(width: 48, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).lineLimit(1)
                    Text(a.country).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Airport

struct AirportCard: View {
    @Environment(AppModel.self) private var model
    let airport: Airport
    let compact: Bool

    var body: some View {
        let traffic = model.traffic(near: airport)
        let wx = model.weather[airport.icao]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(airport.code).font(.title2.weight(.bold).monospaced())
                    Text(airport.name).font(.subheadline)
                    Text([airport.city, airport.country].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.selectAirport(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("Close")
            }
            Grid(alignment: .leading, horizontalSpacing: 14) {
                GridRow {
                    Stat(title: "In the air", value: "\(traffic.air.count)")
                    Stat(title: "On ground", value: "\(traffic.ground.count)")
                    Stat(title: "Runways", value: airport.runwayCount > 0 ? "\(airport.runwayCount)" : "—")
                    Stat(title: "Elevation", value: model.settings.units.altitude(airport.elevationFt))
                }
            }
            if let wx { WeatherRow(wx: wx, units: model.settings.units) }
            if !compact {
                if !airport.runways.isEmpty {
                    Text("Runways  " + airport.runways.joined(separator: "  ·  ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                let nearby = (traffic.air + traffic.ground).prefix(12)
                if !nearby.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(nearby)) { a in
                            Button { model.select(a.hex) } label: {
                                HStack {
                                    Text(a.title).font(.subheadline.weight(.semibold))
                                    Text(a.typeCode ?? "").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(model.settings.units.altitudeShort(a.altitudeFt, onGround: a.onGround)).font(.caption.monospacedDigit())
                                        .foregroundStyle(Theme.altitudeColor(a.altitudeFt, onGround: a.onGround))
                                }
                                .padding(.vertical, 6).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Text("Weather: aviationweather.gov (NOAA). Airport data: OurAirports.").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: compact ? 640 : .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("airportCard")
    }
}

struct WeatherRow: View {
    let wx: AirportWeather
    let units: Units
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let c = wx.category { Text(c).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color(c).opacity(0.3), in: Capsule()).foregroundStyle(color(c)) }
                if let t = wx.tempC { Text(units.altitude == .meters ? "\(Int(t.rounded()))°C" : "\(Int((t * 9 / 5 + 32).rounded()))°F") }
                if let w = wx.windKt {
                    Text(w == 0 ? "Calm" : "Wind \(wx.windDir.map { "\($0)°" } ?? "variable") \(w) kt" + (wx.gustKt.map { ", gusts \($0)" } ?? ""))
                }
                if let v = wx.visibility { Text("Vis \(v) mi") }
            }
            .font(.footnote.weight(.medium))
            Text(wx.raw).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: 14))
    }
    func color(_ c: String) -> Color {
        switch c { case "VFR": return .green; case "MVFR": return .blue; case "IFR": return .red; default: return .purple }
    }
}

// MARK: - Filters

struct FiltersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Toggle("Planes on the ground", isOn: $model.settings.filter.showGround)
                    Toggle("Helicopters", isOn: $model.settings.filter.showHelicopters)
                    Toggle("Gliders, balloons and drones", isOn: $model.settings.filter.showGliders)
                    Toggle("Military only", isOn: $model.settings.filter.militaryOnly)
                } footer: { Text("Planes squawking an emergency always show.") }
                Section("Altitude") {
                    VStack(alignment: .leading) {
                        Text("Above \(model.settings.units.altitude(model.settings.filter.minAltitudeFt))")
                        Slider(value: Binding(get: { Double(model.settings.filter.minAltitudeFt) },
                                              set: { model.settings.filter.minAltitudeFt = Int($0 / 1000) * 1000 }), in: 0...45000)
                    }
                    VStack(alignment: .leading) {
                        let m = model.settings.filter.maxAltitudeFt
                        Text(m >= FlightFilter.altitudeCeiling ? "No upper limit" : "Below \(model.settings.units.altitude(m))")
                        Slider(value: Binding(get: { Double(model.settings.filter.maxAltitudeFt) },
                                              set: { model.settings.filter.maxAltitudeFt = Int($0 / 1000) * 1000 }), in: 1000...Double(FlightFilter.altitudeCeiling))
                    }
                }
                if let al = model.settings.filter.airlineICAO {
                    Section("Airline") {
                        HStack {
                            Text(model.catalog.airlinesByICAO[al]?.name ?? al)
                            Spacer()
                            Button("Show all") { model.settings.filter.airlineICAO = nil }
                        }
                    }
                }
                Section { Button("Reset filters") { model.settings.filter = FlightFilter() }.disabled(!model.settings.filter.isActive) }
            }
            .navigationTitle("Filters")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }
}

// MARK: - Overhead

struct OverheadView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let o = model.overhead()
                List {
                    Section {
                        ForEach(o.list, id: \.0.hex) { a, dist, brg in
                            Button { model.select(a.hex, center: true); dismiss() } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "location.north.fill").rotationEffect(.degrees(brg))
                                        .foregroundStyle(Theme.accent).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(a.title).font(.body.weight(.semibold))
                                        Text([model.catalog.airline(forCallsign: a.callsign)?.name, a.typeCode].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(model.settings.units.distance(dist)).font(.callout.monospacedDigit())
                                        Text(model.settings.units.altitudeShort(a.altitudeFt, onGround: a.onGround)).font(.caption.monospacedDigit())
                                            .foregroundStyle(Theme.altitudeColor(a.altitudeFt, onGround: false))
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    } footer: {
                        Text(o.usingLocation ? "Closest to you, arrow points toward each plane." : "Closest to the middle of the map. Tap the location button to use where you are.")
                    }
                }
                .overlay { if o.list.isEmpty { ContentUnavailableView("No planes nearby yet", systemImage: "binoculars") } }
            }
            .navigationTitle("Planes near me")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }
}

// MARK: - Settings + sources

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("Units") {
                    Picker("Altitude", selection: $model.settings.units.altitude) { Text("Feet").tag(Units.Altitude.feet); Text("Meters").tag(Units.Altitude.meters) }
                    Picker("Speed", selection: $model.settings.units.speed) { Text("Knots").tag(Units.Speed.knots); Text("mph").tag(Units.Speed.mph); Text("km/h").tag(Units.Speed.kmh) }
                    Picker("Distance", selection: $model.settings.units.distance) { Text("Nautical miles").tag(Units.Distance.nm); Text("Miles").tag(Units.Distance.mi); Text("Kilometers").tag(Units.Distance.km) }
                }
                Section("Map") {
                    Picker("Style", selection: $model.settings.look) { ForEach(MapLook.allCases) { Text($0.label).tag($0) } }
                    Toggle("Weather radar", isOn: $model.settings.showRadar)
                    Toggle("Airports", isOn: $model.settings.showAirports)
                    Toggle("Plane labels", isOn: $model.settings.showLabels)
                    Toggle("Flight trail", isOn: $model.settings.showTrail)
                }
                Section {
                    SourceRow(name: "adsb.fi", what: "Live plane positions (main source)", license: "Open data, personal use", url: "https://adsb.fi")
                    SourceRow(name: "adsb.lol", what: "Backup positions and flight paths", license: "ODbL 1.0", url: "https://adsb.lol")
                    SourceRow(name: "Airframes", what: "Today's departure and destination, from planes' own ACARS messages", license: "Community data", url: "https://airframes.io")
                    SourceRow(name: "adsbdb", what: "Airline schedule routes by flight number", license: "Free public API", url: "https://www.adsbdb.com")
                    SourceRow(name: "Planespotters.net", what: "Aircraft photos, credited to each photographer", license: "Photo API terms", url: "https://www.planespotters.net")
                    SourceRow(name: "RainViewer", what: "Weather radar", license: "Free personal use", url: "https://www.rainviewer.com")
                    SourceRow(name: "aviationweather.gov", what: "Airport weather (NOAA, US government)", license: "Public domain", url: "https://aviationweather.gov")
                    SourceRow(name: "OurAirports", what: "Airports and runways", license: "Public domain", url: "https://ourairports.com")
                    SourceRow(name: "OpenFlights", what: "Airline names", license: "ODbL 1.0", url: "https://openflights.org/data")
                    SourceRow(name: "Apple Maps", what: "Base map", license: "Apple", url: "https://www.apple.com/legal/internet-services/maps/")
                } header: { Text("Where the data comes from") } footer: {
                    Text("Positions are broadcast in the open by the planes themselves and collected by volunteers' receivers. Your phone talks to these services directly: no account, no ads, no tracking, nothing about you is sent anywhere. Planes whose owners opted out of tracking (FAA LADD and privacy addresses) are never shown.")
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    Link("Source code (MIT)", destination: URL(string: "https://github.com/abchiaravalle/flight-map")!)
                    LabeledContent("Requests this session") {
                        Text(model.requestLog.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.name) \($0.value)" }.joined(separator: " · "))
                            .font(.caption.monospacedDigit())
                    }
                    Text("Not for navigation. Coverage depends on volunteer receivers, so remote areas and oceans have gaps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 620)
        #endif
    }
}

struct SourceRow: View {
    let name: String, what: String, license: String, url: String
    var body: some View {
        Link(destination: URL(string: url)!) {
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text(name).font(.body.weight(.semibold)); Spacer(); Text(license).font(.caption).foregroundStyle(.secondary) }
                Text(what).font(.caption).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
    }
}
