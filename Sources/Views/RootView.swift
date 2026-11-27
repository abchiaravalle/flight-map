import SwiftUI
import CoreLocation

enum Theme {
    static let accent = Color(red: 1.0, green: 0.78, blue: 0.28)
    static let corner: CGFloat = 26
    static func altitudeColor(_ ft: Int?, onGround: Bool) -> Color {
        let c = AltitudePalette.color(altitudeFt: ft, onGround: onGround)
        return Color(red: c.r, green: c.g, blue: c.b)
    }
    static var legendGradient: LinearGradient {
        LinearGradient(stops: [0, 2000, 6000, 10000, 18000, 28000, 36000, 45000].map {
            .init(color: altitudeColor($0, onGround: false), location: CGFloat($0) / 45000)
        }, startPoint: .leading, endPoint: .trailing)
    }
}

/// Asks for location only when the user taps "my location" (never at launch).
@MainActor final class Locator: NSObject, CLLocationManagerDelegate {
    static let shared = Locator()
    private let manager = CLLocationManager()
    var onAuthorized: (() -> Void)?
    private(set) var authorized = false

    override init() { super.init(); manager.delegate = self }

    func request(_ then: @escaping () -> Void) {
        onAuthorized = then
        manager.requestWhenInUseAuthorization()
        if authorized { then() }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            #if os(iOS)
            self.authorized = s == .authorizedWhenInUse || s == .authorizedAlways
            #else
            self.authorized = s == .authorizedAlways || s == .authorized
            #endif
            if self.authorized { self.onAuthorized?(); self.onAuthorized = nil }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var searchFocused: Bool

    private var wide: Bool {
        #if os(macOS)
        return true
        #else
        return hSize == .regular
        #endif
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            MapCanvas(model: model)
                .ignoresSafeArea()
                .accessibilityIdentifier("map")

            if wide { wideChrome } else { phoneChrome }
            CreditsLine()
        }
        .preferredColorScheme(model.settings.look == .light ? .light : (model.settings.look == .system ? nil : .dark))
        .tint(Theme.accent)
        .sheet(isPresented: $model.showingFilters) { FiltersView().environment(model).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $model.showingSettings) { SettingsView().environment(model).presentationDetents([.large]) }
        .sheet(isPresented: $model.showingOverhead) { OverheadView().environment(model).presentationDetents([.medium, .large]) }
        .onAppear { model.start() }
        // Only ask the networks for planes while someone is looking (good citizen: no background polling).
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.stop() } else if phase == .active { model.start() }
        }
        .onChange(of: searchFocused) { _, f in if f { model.showingSearch = true } }
    }

    // MARK: iPhone

    private var phoneChrome: some View {
        VStack(spacing: 10) {
            topBar
            if model.showingSearch { SearchResultsView(onDone: { searchFocused = false }, maxHeight: 460) }
            HStack(alignment: .top) {
                StatusPill()
                Spacer()
                ControlColumn()
            }
            Spacer(minLength: 0)
            if !model.showingSearch {
                if model.selected != nil {
                    FlightCard(compact: true).transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let a = model.selectedAirport {
                    AirportCard(airport: a, compact: true).transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    HStack { AltitudeLegend(); Spacer() }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 30)   // keeps Apple's map credit ("Maps" logo + Legal) visible underneath
        .animation(.spring(duration: 0.35), value: model.selectedHex)
        .animation(.spring(duration: 0.35), value: model.selectedAirport)
        .animation(.spring(duration: 0.3), value: model.showingSearch)
    }

    // MARK: iPad + Mac

    private var wideChrome: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                topBar
                if model.showingSearch {
                    SearchResultsView(onDone: { searchFocused = false }, maxHeight: 620)
                } else if model.selected != nil {
                    FlightCard(compact: false)
                } else if let a = model.selectedAirport {
                    AirportCard(airport: a, compact: false)
                }
                Spacer(minLength: 0)
                AltitudeLegend().padding(.bottom, 26)   // Apple's map credit sits under it
            }
            .frame(width: 380)
            .animation(.spring(duration: 0.35), value: model.selectedHex)
            .animation(.spring(duration: 0.35), value: model.selectedAirport)
            VStack(alignment: .trailing, spacing: 10) {
                StatusPill()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            ControlColumn()
        }
        .padding(16)
    }

    // MARK: search bar

    private var topBar: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Flight, airport, or airline", text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                .submitLabel(.search)
                #endif
                .accessibilityIdentifier("search")
            if model.showingSearch {
                Button {
                    model.searchText = ""; model.showingSearch = false; searchFocused = false
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search")
            } else if let al = model.settings.filter.airlineICAO {
                Button { model.settings.filter.airlineICAO = nil } label: {
                    HStack(spacing: 4) { Text(al).font(.caption.weight(.bold)); Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.accent.opacity(0.25), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show all airlines")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

// MARK: - Status

struct StatusPill: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let age = model.status.lastUpdate.map { ctx.date.timeIntervalSince($0) } ?? .infinity
            let live = age < 20
            HStack(spacing: 7) {
                Circle().fill(live ? Color.green : (model.status.lastUpdate == nil ? Color.gray : Color.orange))
                    .frame(width: 7, height: 7)
                    .shadow(color: live ? .green.opacity(0.8) : .clear, radius: 3)
                if let p = model.status.problem, !live {
                    Text(p).lineLimit(2)
                } else if model.status.lastUpdate == nil {
                    Text("Connecting…")
                } else {
                    Text("\(model.visibleCount.formatted()) planes")
                        .contentTransition(.numericText())
                    if model.status.partial { Text("· zoom in for all").foregroundStyle(.secondary) }
                }
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("status")
        }
    }
}

struct AltitudeLegend: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let meters = model.settings.units.altitude == .meters
        VStack(alignment: .leading, spacing: 4) {
            Capsule().fill(Theme.legendGradient).frame(width: 190, height: 6)
            HStack {
                ForEach(meters ? ["0", "3k", "6k", "9k", "12k m"] : ["0", "10k", "20k", "30k", "40k ft"], id: \.self) { t in
                    Text(t)
                    if t != (meters ? "12k m" : "40k ft") { Spacer(minLength: 0) }
                }
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 196)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Altitude colors, from low in coral to high in violet")
    }
}

// MARK: - Controls

struct ControlColumn: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                Menu {
                    Picker("Map", selection: $model.settings.look) {
                        ForEach(MapLook.allCases) { Text($0.label).tag($0) }
                    }
                    Divider()
                    Toggle("Weather radar", systemImage: "cloud.rain", isOn: $model.settings.showRadar)
                    Toggle("Airports", systemImage: "airplane.departure", isOn: $model.settings.showAirports)
                    Toggle("Labels", systemImage: "textformat", isOn: $model.settings.showLabels)
                    Toggle("Flight trail", systemImage: "point.topleft.down.to.point.bottomright.curvepath", isOn: $model.settings.showTrail)
                } label: {
                    controlIcon("square.3.layers.3d")
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("Map layers")
                .accessibilityIdentifier("layers")

                Button { model.showingFilters = true } label: {
                    controlIcon(model.settings.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
                .accessibilityLabel("Filters")
                .accessibilityIdentifier("filters")

                Button { model.showingOverhead = true } label: { controlIcon("binoculars") }
                    .accessibilityLabel("Planes near me")
                    .accessibilityIdentifier("overhead")

                Button {
                    Locator.shared.request {
                        if let c = model.userLocation { model.centerRequest = .init(center: c, spanDeg: 1.2) }
                    }
                } label: { controlIcon("location") }
                .accessibilityLabel("My location")

                Button { model.showingSettings = true } label: { controlIcon("gearshape") }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("settings")
            }
        }
        .buttonStyle(.plain)
    }

    private func controlIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 46, height: 46)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}


/// Small source credit on the map itself (adsb.fi asks for a visible credit with a link; RainViewer too while radar
/// is on). Sits bottom-right, opposite Apple's own map credit.
struct CreditsLine: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 6) {
                Spacer()
                Link("adsb.fi", destination: URL(string: "https://adsb.fi")!)
                Text("·")
                Link("adsb.lol", destination: URL(string: "https://adsb.lol")!)
                if model.settings.showRadar {
                    Text("·")
                    Link("Radar: RainViewer", destination: URL(string: "https://www.rainviewer.com")!)
                }
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white.opacity(0.75))
            .shadow(color: .black.opacity(0.7), radius: 2)
            .padding(.trailing, 14)
            .padding(.bottom, 4)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .padding(.bottom, 10)
        .allowsHitTesting(true)
    }
}
